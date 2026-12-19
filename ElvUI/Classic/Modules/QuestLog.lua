-- ElvUI Quest Log :: v5 — окно на виджетах ElvUI.
--
-- Левая панель: зоны с количеством квестов "(n)", квесты с уровнем и отступом,
-- маркер "*" только у отслеживаемых, выполненные приглушены.
-- Right panel: quest title, Show + Link under it, then objectives/description.
-- Shift+click: chat open → link, else track; Ctrl+click → track. Show: Questie/SQL.

local E = unpack(ElvUI)
if type(E) ~= 'table' then return end

local QL = E:NewModule('ElvUI_QuestLog')
local S = E:GetModule('Skins', true)

local W, H = 620, 680
local HEADER, SUB, FOOT = 26, 10, 28
local LIST_W = 236
local GAP = 4

local GetNumQuestLogEntries = GetNumQuestLogEntries
local GetQuestLogTitle = GetQuestLogTitle
local GetQuestLogQuestText = GetQuestLogQuestText
local GetQuestLogLeaderBoard = GetQuestLogLeaderBoard
local GetNumQuestLeaderBoards = GetNumQuestLeaderBoards
local SelectQuestLogEntry = SelectQuestLogEntry
local GetQuestLogSelection = GetQuestLogSelection
local IsQuestWatched = IsQuestWatched
local AddQuestWatch = AddQuestWatch
local RemoveQuestWatch = RemoveQuestWatch
local GetContainerNumSlots = GetContainerNumSlots
local GetContainerItemLink = GetContainerItemLink
local GetContainerItemInfo = GetContainerItemInfo
local PickupContainerItem = PickupContainerItem
local DeleteCursorItem = DeleteCursorItem
local ClearCursor = ClearCursor
local CursorHasItem = CursorHasItem
local GetItemInfo = GetItemInfo

local frame, listContent, listScroll, detailTitle, detailText, detailContent, showBtn, linkBtn, rewardText
local rewardLabel, choiceLabel, rewardsHeader, rewardHost
local rewardSlots, choiceSlots, objItemSlots = {}, {}, {}
local objItemHost
local rows, entries = {}, {}
local MAX_OBJ_ITEM_SLOTS = 8
local selectedIndex = 0
local peerQuests = {}   -- [sender] = { [questID] = true }
local commCount = 0
local questCount, questHolders, broadcastQuests, onQuestComm
local refreshDetail -- forward: selectQuestEntry calls it before the definition
local shareBtn
-- Collapsed headers omit child rows from GetQuestLogTitle → count would be 0.
-- Cache last known per-zone totals; refill by a silent expand/collapse when missing.
local headerCounts = {} -- [title] = number
local suppressQuestLogRefresh = false

local function stripRealm(name)
	if type(name) ~= 'string' then return name end
	if Ambiguate then return Ambiguate(name, 'none') end
	return name:match('^([^-]+)') or name
end

-- Blizzard QuestLogFrame: IsUnitOnQuest(questLogIndex, "partyN") — no IsInGroup gate.
-- Also scan raidN and IsUnitOnQuestByQuestID when present (Raven).
local function partyHoldersByIndex(index, questID)
	local names, seen = {}, {}
	if not (index and index > 0) then return names end

	local function addUnit(u)
		if not u or (UnitIsUnit and UnitIsUnit(u, 'player')) then return end
		if not UnitExists or not UnitExists(u) then return end
		local has = false
		if type(IsUnitOnQuest) == 'function' then
			local ok, v = pcall(IsUnitOnQuest, index, u)
			has = ok and v and true or false
		end
		if not has and questID and questID > 0 and type(IsUnitOnQuestByQuestID) == 'function' then
			local ok, v = pcall(IsUnitOnQuestByQuestID, questID, u)
			has = ok and v and true or false
		end
		if not has then return end
		local nm = UnitName(u)
		if nm and not seen[nm] then
			seen[nm] = true
			names[#names + 1] = nm
		end
	end

	-- Stock path: party1..GetNumSubgroupMembers (or GetNumPartyMembers on older clients).
	local pn = (GetNumSubgroupMembers and GetNumSubgroupMembers())
		or (GetNumPartyMembers and GetNumPartyMembers())
		or 0
	for i = 1, pn do
		addUnit('party' .. i)
	end

	-- Full raid (stock UI only checks the subgroup).
	local rn = 0
	if GetNumRaidMembers then
		rn = GetNumRaidMembers() or 0
	elseif IsInRaid and IsInRaid() and GetNumGroupMembers then
		rn = GetNumGroupMembers() or 0
	end
	for i = 1, rn do
		addUnit('raid' .. i)
	end

	return names
end

local function inGroupNow()
	local n = (GetNumGroupMembers and GetNumGroupMembers())
		or (GetNumRaidMembers and GetNumRaidMembers())
		or (GetNumPartyMembers and GetNumPartyMembers())
		or 0
	if n and n > 0 then return true end
	if IsInGroup and IsInGroup() then return true end
	if IsInRaid and IsInRaid() then return true end
	return false
end

function broadcastQuests()
	if not inGroupNow() then return end
	local ids = {}
	for _, e in ipairs(entries) do
		if not e.isHeader and e.questID and e.questID > 0 then ids[#ids + 1] = e.questID end
	end
	if #ids == 0 then return end
	local channel = IsInRaid() and 'RAID' or 'PARTY'
	pcall(SendAddonMessage, 'RQL1', table.concat(ids, ','), channel)
end

function onQuestComm(prefix, msg, sender)
	if prefix ~= 'RQL1' or type(msg) ~= 'string' or not sender then return end
	sender = stripRealm(sender)
	if sender == UnitName('player') then return end
	local set = {}
	for id in msg:gmatch('%d+') do set[tonumber(id)] = true end
	peerQuests[sender] = set
	commCount = commCount + 1
	if QL then QL.commCount = commCount end
end

function questCount(id, index)
	-- Native party check (Blizzard/pfUI) + RQL1 peers, deduped by name.
	local seen, n = {}, 1
	local me = UnitName('player')
	if me then seen[me] = true end
	for _, nm in ipairs(partyHoldersByIndex(index, id)) do
		if not seen[nm] then
			seen[nm] = true
			n = n + 1
		end
	end
	if id then
		for sender, set in pairs(peerQuests) do
			local nm = stripRealm(sender)
			if set[id] and nm and not seen[nm] then
				seen[nm] = true
				n = n + 1
			end
		end
	end
	return n
end

function questHolders(id, index)
	local names = { UnitName('player') }
	local seen = { [UnitName('player') or ''] = true }
	for _, nm in ipairs(partyHoldersByIndex(index, id)) do
		if not seen[nm] then
			seen[nm] = true
			names[#names + 1] = nm
		end
	end
	if id then
		for sender, set in pairs(peerQuests) do
			local nm = stripRealm(sender)
			if set[id] and nm and not seen[nm] then
				seen[nm] = true
				names[#names + 1] = nm
			end
		end
	end
	return names
end

-- Теги как в Questie (tooltip "(Elite)" / "(Dungeon)"): QuestieDB:GetQuestTagInfo
-- + правки, где клиент врёт (709 Solution to Doom → Elite, не Dungeon).
local QUEST_TAG_FIX = {
	[709] = 'Elite', -- Solution to Doom
}

local function questieDB()
	if type(_G.QuestieLoader) == 'table' and _G.QuestieLoader.ImportModule then
		local ok, db = pcall(_G.QuestieLoader.ImportModule, _G.QuestieLoader, 'QuestieDB')
		if ok and type(db) == 'table' then return db end
	end
	return nil
end

local function resolveQuestTag(tag, questID)
	if questID and QUEST_TAG_FIX[questID] then
		return QUEST_TAG_FIX[questID]
	end
	if questID and questID ~= 0 then
		local QDB = questieDB()
		if QDB and type(QDB.GetQuestTagInfo) == 'function' then
			local ok, _, tagName = pcall(QDB.GetQuestTagInfo, QDB, questID)
			if ok and type(tagName) == 'string' and tagName ~= '' then return tagName end
		end
		if type(GetQuestTagInfo) == 'function' then
			local ok, _, tagName = pcall(GetQuestTagInfo, questID)
			if ok and type(tagName) == 'string' and tagName ~= '' then return tagName end
		end
	end
	if type(tag) == 'string' and tag ~= '' then return tag end
	return nil
end

local function questTagSuffix(tag, questID)
	local name = resolveQuestTag(tag, questID)
	if not name then return '' end
	-- в Questie на карте — (Elite); в журнале оставляем [Elite]
	return ' |cffffffff[' .. name .. ']|r'
end

local function chatEditOpen()
	if ChatEdit_GetActiveWindow then
		local edit = ChatEdit_GetActiveWindow()
		if edit and edit.IsVisible and edit:IsVisible() then return edit end
	end
	local box = _G.ChatFrameEditBox or (_G.ChatFrame1EditBox)
	if box and box.IsVisible and box:IsVisible() then return box end
	return nil
end

local function toggleQuestWatch(questID)
	if not questID or questID == 0 then return end
	if isTracked(questID) then
		pcall(RemoveQuestWatch, questID)
	else
		pcall(AddQuestWatch, questID)
	end
	QL:Refresh()
end
-- После Abandon: спросить, удалить ли предметы квеста (не автоматом).
local pendingAbandonDelete = nil

local FONT_SMALL = 11
local SLOT = 32
local SLOT_GAP = 4
local MAX_REWARD_SLOTS = 8
local MAX_CHOICE_SLOTS = 6

-- normFont появляется только после инициализации ElvUI: берём по требованию.
local function borderColor()
	return (E.media and E.media.bordercolor) or { 0.22, 0.22, 0.24 }
end

local function font()
	return (E.media and E.media.normFont) or 'Fonts\\FRIZQT__.TTF'
end

--------------------------------------------------------------------------------
-- Questie
--------------------------------------------------------------------------------

local function questieMap()
	if type(_G.QuestieLoader) == 'table' and _G.QuestieLoader.ImportModule then
		local ok, map = pcall(_G.QuestieLoader.ImportModule, _G.QuestieLoader, 'QuestieMap')
		if ok and type(map) == 'table' then return map end
	end
	return _G.QuestieMap
end

local function isTracked(questID)
	if not questID or type(IsQuestWatched) ~= 'function' then return false end
	local ok, v = pcall(IsQuestWatched, questID)
	return ok and v or false
end

local function currentQuestID()
	if QL.selectedQuestID and QL.selectedQuestID ~= 0 then return QL.selectedQuestID end
	if selectedIndex and selectedIndex > 0 then
		local t = { pcall(GetQuestLogTitle, selectedIndex) }
		if t[1] and t[9] and t[9] ~= 0 then return t[9] end
	end
	return 0
end

local function questieDB()
	if type(_G.QuestieLoader) ~= 'table' or not _G.QuestieLoader.ImportModule then return nil end
	local ok, db = pcall(_G.QuestieLoader.ImportModule, _G.QuestieLoader, 'QuestieDB')
	if ok and type(db) == 'table' then return db end
	return nil
end

-- itemId → true: sourceItemId + item objectives + requiredSourceItems
local function questieItemIds(questID)
	local ids = {}
	if not questID or questID == 0 then return ids end
	local QDB = questieDB()
	if not QDB then return ids end

	if type(QDB.GetQuest) == 'function' then
		local ok, q = pcall(QDB.GetQuest, QDB, questID)
		if ok and type(q) == 'table' then
			if type(q.sourceItemId) == 'number' and q.sourceItemId > 0 then
				ids[q.sourceItemId] = true
			end
			if type(q.ObjectiveData) == 'table' then
				for _, od in pairs(q.ObjectiveData) do
					if type(od) == 'table' and od.Type == 'item' and type(od.Id) == 'number' then
						ids[od.Id] = true
					end
				end
			end
			if type(q.SpecialObjectives) == 'table' then
				for itemId, od in pairs(q.SpecialObjectives) do
					if type(itemId) == 'number' then
						ids[itemId] = true
					elseif type(od) == 'table' and type(od.Id) == 'number' then
						ids[od.Id] = true
					end
				end
			end
		end
	end

	if type(QDB.QueryQuestSingle) == 'function' then
		local src = QDB.QueryQuestSingle(questID, 'sourceItemId')
		if type(src) == 'number' and src > 0 then ids[src] = true end
		local req = QDB.QueryQuestSingle(questID, 'requiredSourceItems')
		if type(req) == 'table' then
			for _, id in pairs(req) do
				if type(id) == 'number' and id > 0 then ids[id] = true end
			end
		end
		local objs = QDB.QueryQuestSingle(questID, 'objectives')
		if type(objs) == 'table' and type(objs[3]) == 'table' then
			for _, row in pairs(objs[3]) do
				local id = type(row) == 'table' and row[1] or nil
				if type(id) == 'number' and id > 0 then ids[id] = true end
			end
		end
	end
	return ids
end

local function activeQuestIds()
	local set = {}
	local ok, num = pcall(GetNumQuestLogEntries)
	if not ok or not num then return set end
	for i = 1, num do
		local t = { pcall(GetQuestLogTitle, i) }
		if t[1] and t[5] ~= true then
			local qid = tonumber(t[9]) or 0
			if qid ~= 0 then set[qid] = true end
		end
	end
	return set
end

local function itemsNeededByOtherQuests(exceptQuestID)
	local need = {}
	local active = activeQuestIds()
	for qid in pairs(active) do
		if qid ~= exceptQuestID then
			for id in pairs(questieItemIds(qid)) do
				need[id] = true
			end
		end
	end
	return need
end

local function parseItemId(link)
	if type(link) ~= 'string' then return nil end
	local id = link:match('item:(%d+)')
	return id and tonumber(id) or nil
end

-- Слоты в сумках для предметов отменённого квеста, если они не нужны другим активным.
local function bagSlotsForAbandon(questID)
	local mine = questieItemIds(questID)
	local keep = itemsNeededByOtherQuests(questID)
	local slots = {}
	local names = {}
	for bag = 0, 4 do
		local n = GetContainerNumSlots and GetContainerNumSlots(bag) or 0
		for slot = 1, n do
			local link = GetContainerItemLink and GetContainerItemLink(bag, slot)
			local id = parseItemId(link)
			if id and mine[id] and not keep[id] then
				local _, count = GetContainerItemInfo(bag, slot)
				local name = link:match('%[(.-)%]') or tostring(id)
				if GetItemInfo then
					local ok, n2 = pcall(GetItemInfo, id)
					if ok and n2 then name = n2 end
				end
				slots[#slots + 1] = { bag = bag, slot = slot, id = id, count = count or 1, name = name }
				names[#names + 1] = (count and count > 1) and (name .. ' x' .. count) or name
			end
		end
	end
	return slots, names
end

local function deleteAbandonItems(list)
	if type(list) ~= 'table' then return 0 end
	if CursorHasItem and CursorHasItem() and ClearCursor then ClearCursor() end
	local n = 0
	for _, it in ipairs(list) do
		if it.bag and it.slot and GetContainerItemLink(it.bag, it.slot) then
			PickupContainerItem(it.bag, it.slot)
			if CursorHasItem and CursorHasItem() then
				DeleteCursorItem()
				n = n + 1
			end
			if CursorHasItem and CursorHasItem() and ClearCursor then ClearCursor() end
		end
	end
	return n
end

local function tryOfferAbandonDelete()
	local p = pendingAbandonDelete
	if not p or not p.questID then return end
	if activeQuestIds()[p.questID] then return end -- ещё не отменили / отменили попап
	pendingAbandonDelete = nil
	if not p.slots or #p.slots == 0 then return end

	local lines = table.concat(p.names or {}, ', ')
	if #lines > 180 then lines = lines:sub(1, 177) .. '...' end
	E.PopupDialogs.ELVUI_QUEST_ABANDON_DELETE = E.PopupDialogs.ELVUI_QUEST_ABANDON_DELETE or {}
	local dlg = E.PopupDialogs.ELVUI_QUEST_ABANDON_DELETE
	dlg.text = 'Удалить предметы отменённого квеста?\n\n|cffffd100' .. (p.title or '') .. '|r\n' .. lines
	dlg.button1 = 'Да'
	dlg.button2 = 'Нет'
	dlg.timeout = 0
	dlg.whileDead = 1
	dlg.hideOnEscape = 1
	dlg.preferredIndex = 3
	dlg.OnAccept = function()
		local deleted = deleteAbandonItems(p.slots)
		if deleted > 0 and E.Print then
			E:Print(string.format('QuestLog: удалено предметов — %d', deleted))
		end
	end
	dlg.OnCancel = function() end
	E:StaticPopup_Show('ELVUI_QUEST_ABANDON_DELETE')
	-- поверх журнала
	if _G.C_Timer and _G.C_Timer.After then
		_G.C_Timer.After(0, function()
			for i = 1, 4 do
				local pop = _G['ElvUI_StaticPopup' .. i]
				if pop and pop:IsShown() and pop.which == 'ELVUI_QUEST_ABANDON_DELETE' then
					pop:SetFrameStrata('FULLSCREEN_DIALOG')
					pop:SetFrameLevel(((frame and frame:GetFrameLevel()) or 1) + 100)
					pop:Raise()
				end
			end
		end)
	end
end

local function armAbandonDelete(questID, title)
	if not questID or questID == 0 then
		pendingAbandonDelete = nil
		return
	end
	local slots, names = bagSlotsForAbandon(questID)
	pendingAbandonDelete = {
		questID = questID,
		title = title or '',
		slots = slots,
		names = names,
	}
end

-- RavenQuestData.z / Questie zone = classic areaId, не uiMapID.
-- SetMapID(areaId) на Raven оставляет карту без арта → «ломается представление»
-- и RavenWorldMap теряет полётки (Refresh на невалидном mapID → 0 пинов).
local function resolveUiMapID(id)
	id = tonumber(id)
	if not id then return nil end
	if type(C_Map) == 'table' and C_Map.GetMapInfo and C_Map.GetMapInfo(id) then
		return id
	end
	if type(_G.QuestieLoader) == 'table' and _G.QuestieLoader.ImportModule then
		local ok, ZoneDB = pcall(_G.QuestieLoader.ImportModule, _G.QuestieLoader, 'ZoneDB')
		if ok and type(ZoneDB) == 'table' and type(ZoneDB.GetUiMapIdByAreaId) == 'function' then
			local ui = ZoneDB:GetUiMapIdByAreaId(id)
			if ui and C_Map.GetMapInfo(ui) then return ui end
		end
	end
	return nil
end

local function refreshRavenMapPins()
	local WM = E:GetModule('WorldMap', true)
	if WM and type(WM.RavenMap_RefreshAll) == 'function' then
		WM:RavenMap_RefreshAll()
	end
end

-- Interior dungeon/raid uiMapIDs (ElvRavenMapInstanceUiMaps values).
local function isInstanceInteriorMap(mapID)
	mapID = tonumber(mapID)
	local uiMaps = _G.ElvRavenMapInstanceUiMaps
	if not (mapID and uiMaps) then return false end
	for _, id in pairs(uiMaps) do
		if id == mapID then return true end
	end
	return false
end

local function entranceZoneForInstanceUiMap(instUiMap)
	instUiMap = tonumber(instUiMap)
	local uiMaps = _G.ElvRavenMapInstanceUiMaps
	local list = _G.ElvRavenMapInstances
	if not (instUiMap and uiMaps and list) then return nil end
	local key
	for k, id in pairs(uiMaps) do
		if id == instUiMap then key = k break end
	end
	if not key then return nil end
	for _, e in ipairs(list) do
		if e[5] == key and e[1] and C_Map.GetMapInfo(e[1]) then
			return e[1]
		end
	end
	return nil
end

-- After Show→close, WorldMapFrame often stays on instance uiMap (0 flights/dungeons)
-- or FULLSCREEN_DIALOG breaks UIPanel. Restore outdoor mapID on Hide.
local pendingRestoreMapID = nil
local mapHideHooked = false

local function hookMapRestoreOnHide()
	if mapHideHooked then return end
	local wm = _G.WorldMapFrame
	if not (wm and wm.HookScript) then return end
	mapHideHooked = true
	wm:HookScript('OnHide', function(self)
		local restore = pendingRestoreMapID
		pendingRestoreMapID = nil
		if not restore then return end
		if not (self.SetMapID and C_Map and C_Map.GetMapInfo(restore)) then return end
		local WM = E:GetModule('WorldMap', true)
		if WM then
			WM._ravenInstanceReturn = nil
		end
		pcall(self.SetMapID, self, restore)
	end)
end

-- Show opens the map on top of the quest log (do not close the log).
-- ESC: map first (quest stays), second ESC closes quest — via UISpecialFrames gate.
local pendingReturnToQuestLog = false
local questMapHideHooked = false
local questEscSuppressed = false

local function setQuestLogEscClosable(enabled)
	if type(UISpecialFrames) ~= 'table' then return end
	if enabled then
		questEscSuppressed = false
		for _, name in ipairs(UISpecialFrames) do
			if name == 'ElvUI_QuestLog' then return end
		end
		table.insert(UISpecialFrames, 'ElvUI_QuestLog')
	else
		questEscSuppressed = true
		for i = #UISpecialFrames, 1, -1 do
			if UISpecialFrames[i] == 'ElvUI_QuestLog' then
				table.remove(UISpecialFrames, i)
			end
		end
	end
end

-- CloseWindows: HideUIPanel(map) → OnHide → CloseSpecialWindows (same ESC).
-- Keep quest out of UISpecialFrames for that synchronous CloseSpecialWindows call.
local closeSpecialHooked = false
local function hookCloseSpecialWindows()
	if closeSpecialHooked then return end
	if type(_G.CloseSpecialWindows) ~= 'function' then return end
	closeSpecialHooked = true
	local orig = _G.CloseSpecialWindows
	_G.CloseSpecialWindows = function(...)
		if questEscSuppressed then
			setQuestLogEscClosable(false)
		end
		return orig(...)
	end
end

local function extendMapMaxZoom(sc)
	-- One extra zoom-in step past stock max (~+35%).
	if not (sc and type(sc.zoomLevels) == 'table' and #sc.zoomLevels > 0) then return end
	local last = sc.zoomLevels[#sc.zoomLevels]
	if not (last and last.scale) or last.elvRavenExtra then return end
	sc.zoomLevels[#sc.zoomLevels + 1] = {
		scale = last.scale * 1.35,
		layerIndex = last.layerIndex or 1,
		elvRavenExtra = true,
	}
end

local function ensureMapWheelZoom(wm, resetZoom)
	local sc = wm and wm.ScrollContainer
	if not sc then return end
	sc:EnableMouseWheel(true)
	local full = _G.MAP_CANVAS_MOUSE_WHEEL_ZOOM_BEHAVIOR_FULL or 2
	if sc.SetMouseWheelZoomMode then
		sc:SetMouseWheelZoomMode(full)
	else
		sc.mouseWheelZoomMode = full
	end
	extendMapMaxZoom(sc)
	if not sc.ElvQLWheelZoom then
		sc.ElvQLWheelZoom = true
		-- Zoom exactly under cursor via InstantPanAndZoom + GetNormalizedCursorPosition
		-- (ElvUI RawHooks GetCursorPosition for smaller-map scale — do not re-derive coords).
		sc:SetScript('OnMouseWheel', function(self, delta)
			local fullMode = _G.MAP_CANVAS_MOUSE_WHEEL_ZOOM_BEHAVIOR_FULL or 2
			if self.SetMouseWheelZoomMode then
				self:SetMouseWheelZoomMode(fullMode)
			else
				self.mouseWheelZoomMode = fullMode
			end
			extendMapMaxZoom(self)
			if not self.InstantPanAndZoom or not self.GetCurrentZoomRange then return end
			local nx, ny = 0.5, 0.5
			if self.GetNormalizedCursorPosition then
				local x, y = self:GetNormalizedCursorPosition()
				if x and y then nx, ny = x, y end
			end
			local nextOut, nextIn = self:GetCurrentZoomRange()
			local cur = self:GetCanvasScale() or 1
			if delta > 0 then
				if nextIn and nextIn > cur + 0.001 then
					self:InstantPanAndZoom(nextIn, nx, ny)
				end
			else
				-- Do not zoom out past the default (min) scale.
				if nextOut and nextOut < cur - 0.001 then
					self:InstantPanAndZoom(nextOut, nx, ny)
				end
			end
		end)
	end
	if resetZoom and sc.ResetZoom then
		pcall(sc.ResetZoom, sc)
	end
end

local function pinWorldMapFrame(wm)
	-- Keep smaller world map rigidly centered (UIPanel + quest log can shove it).
	if not (wm and E and E.UIParent) then return end
	wm:ClearAllPoints()
	wm:SetPoint('CENTER', E.UIParent, 'CENTER', 0, 0)
end

local function hookQuestLogReturnOnMapHide()
	if questMapHideHooked then return end
	local wm = _G.WorldMapFrame
	if not (wm and wm.HookScript) then return end
	questMapHideHooked = true
	wm:HookScript('OnHide', function()
		-- CloseWindows order: HideUIPanel(map) → OnHide → CloseSpecialWindows.
		-- Re-adding ElvUI_QuestLog here makes the same ESC close the quest log too.
		-- Defer ESC restore to the next frame.
		local returnQL = pendingReturnToQuestLog
		pendingReturnToQuestLog = false
		local function afterEsc()
			setQuestLogEscClosable(true)
			if returnQL and frame and not frame:IsShown() then
				frame:Show()
			end
		end
		if _G.C_Timer and _G.C_Timer.After then
			_G.C_Timer.After(0, afterEsc)
		else
			afterEsc()
		end
	end)
	wm:HookScript('OnShow', function()
		-- Any time map + quest log are both up, first ESC must close map only.
		if frame and frame:IsShown() then
			setQuestLogEscClosable(false)
		end
	end)
end

local function openWorldMapAt(mapID, pctX, pctY)
	-- pctX/pctY: 0..1 (доля холста), не проценты Questie.
	mapID = resolveUiMapID(mapID)
	if not mapID then return false end

	local wm = _G.WorldMapFrame
	if not wm then return false end

	-- Keep quest log open; suppress its ESC while the map is up.
	if frame and frame:IsShown() then
		pendingReturnToQuestLog = true
		setQuestLogEscClosable(false)
		hookQuestLogReturnOnMapHide()
	end

	hookMapRestoreOnHide()
	local prev = wm.GetMapID and wm:GetMapID()
	if prev and not isInstanceInteriorMap(prev) and C_Map.GetMapInfo(prev) then
		pendingRestoreMapID = prev
	elseif type(C_Map) == 'table' and C_Map.GetBestMapForUnit then
		pendingRestoreMapID = C_Map.GetBestMapForUnit('player') or prev
	else
		pendingRestoreMapID = prev
	end

	if type(ShowUIPanel) == 'function' then
		pcall(ShowUIPanel, wm)
	elseif wm.Show then
		pcall(wm.Show, wm)
	end
	-- ShowUIPanel can hide DIALOG frames; keep quest log open under the map.
	if pendingReturnToQuestLog and frame and not frame:IsShown() then
		frame:Show()
	end
	if pendingReturnToQuestLog then
		setQuestLogEscClosable(false)
	end
	-- Above quest log for clicks; do not let UIPanel shove the frame.
	if wm.SetFrameStrata then
		pcall(wm.SetFrameStrata, wm, 'FULLSCREEN')
	end
	pinWorldMapFrame(wm)

	local WM = E:GetModule('WorldMap', true)
	if isInstanceInteriorMap(mapID) and WM and type(WM.RavenMap_OpenInstanceMap) == 'function' then
		local ret = entranceZoneForInstanceUiMap(mapID) or pendingRestoreMapID
		WM:RavenMap_OpenInstanceMap(mapID, ret)
	elseif wm.SetMapID then
		-- Повторный Show на ту же зону: SetMapID иногда no-op — сброс через текущую.
		local cur = wm.GetMapID and wm:GetMapID()
		if cur == mapID and type(C_Map) == 'table' and C_Map.GetBestMapForUnit then
			local pid = C_Map.GetBestMapForUnit('player')
			if pid and pid ~= mapID and C_Map.GetMapInfo(pid) then
				pcall(wm.SetMapID, wm, pid)
			end
		end
		pcall(wm.SetMapID, wm, mapID)
	end

	-- Wheel zoom + default zoomed-out after SetMapID (zoom levels recreate).
	ensureMapWheelZoom(wm, true)
	pinWorldMapFrame(wm)

	-- Focus quest point without SetScrollChildPosition (nil on this client).
	if pctX and pctY then
		local sc = wm.ScrollContainer
		if sc and sc.InstantPanAndZoom then
			local minS = (sc.GetScaleForMinZoom and sc:GetScaleForMinZoom()) or 1
			pcall(sc.InstantPanAndZoom, sc, minS, pctX, pctY)
		end
	end

	-- Полётки/корабли Raven пересобираются после смены mapID.
	if _G.C_Timer and _G.C_Timer.After then
		_G.C_Timer.After(0, function()
			refreshRavenMapPins()
			-- Re-assert wheel mode only (do not ResetZoom — user may already be zooming).
			ensureMapWheelZoom(wm, false)
		end)
	else
		refreshRavenMapPins()
	end
	return true
end

-- Кружок-подсветка точки на карте (Show).
local mapRing
local function showMapRing(mapID, pctX, pctY)
	local wm = _G.WorldMapFrame
	if not (wm and wm.GetCanvas and wm:IsShown()) then
		if mapRing then mapRing:Hide() end
		return
	end
	local canvas = wm:GetCanvas()
	if not canvas then return end
	-- прятать кольцо при закрытии карты
	if not wm._ravenRingHooked then
		wm._ravenRingHooked = true
		wm:HookScript('OnHide', function() if mapRing then mapRing:Hide() end end)
	end
	-- Круг убираем и при Zoom Out.
	if not wm._ravenRingZoomHooked then
		wm._ravenRingZoomHooked = true
		local zoom = _G.WorldMapZoomOutButton
		if zoom then
			zoom:HookScript('OnClick', function() if mapRing then mapRing:Hide() end end)
		end
	end

	if not mapRing then
		mapRing = CreateFrame('Frame', nil, wm)
		mapRing:SetSize(64, 64)
		mapRing:SetFrameStrata(wm:GetFrameStrata() or 'FULLSCREEN')
		mapRing:SetFrameLevel((wm:GetFrameLevel() or 0) + 300)
		mapRing.tex = mapRing:CreateTexture(nil, 'OVERLAY')
		mapRing.tex:SetAllPoints()
		mapRing.tex:SetTexture('Interface\\AddOns\\ElvUI\\Core\\Media\\Textures\\RavenRing')
		mapRing.tex:SetVertexColor(1, 0.2, 0.2, 1)
		mapRing.tex:SetBlendMode('ADD')
		mapRing.elapsed = 0
		mapRing:SetScript('OnUpdate', function(self, dt)
			self.elapsed = (self.elapsed or 0) + dt
			if self.elapsed > 8 then self:Hide() return end
			self.tex:SetAlpha(0.55 + 0.35 * math.abs(math.sin(self.elapsed * 2)))
		end)
	end

	mapRing:SetParent(wm)
	mapRing:SetFrameStrata(wm:GetFrameStrata() or 'FULLSCREEN')
	mapRing:SetFrameLevel((wm:GetFrameLevel() or 0) + 300)
	mapRing:ClearAllPoints()
	mapRing:SetPoint('CENTER', canvas, 'TOPLEFT', (pctX or 0.5) * (canvas:GetWidth() or 1), -(pctY or 0.5) * (canvas:GetHeight() or 1))
	mapRing.elapsed = 0
	mapRing.tex:SetAlpha(0.6)
	mapRing:Show()
end
-- Резервный показ по SQL-данным, когда Questie нет/молчит.
-- d.z = areaId (WorldMapArea); на карту отдаём только uiMapID.
local function showSql(questID)
	local d = _G.RavenQuestData and _G.RavenQuestData[questID]
	if not d then return false end

	local areaId = d.z
	local bounds = areaId and _G.RavenQuestBounds and _G.RavenQuestBounds[areaId]
	local pos = d.o and d.o[1] or d.g or d.e
	local pctX, pctY
	if pos and bounds then
		local w, h, left, top = bounds[1], bounds[2], bounds[3], bounds[4]
		if w and w > 0 and h and h > 0 then
			pctX = (left - pos[2]) / w
			pctY = (top - pos[3]) / h
			if pctX < 0 or pctX > 1 or pctY < 0 or pctY > 1 then pctX, pctY = nil, nil end
		end
	end

	local uiMap = resolveUiMapID(areaId)
	if not uiMap then return false end
	local ok = openWorldMapAt(uiMap, pctX, pctY)
	if ok then showMapRing(uiMap, pctX, pctY) end
	return ok
end

local function showOnMap()
	local questID = currentQuestID()
	if questID == 0 then
		E:Print('Quest Log: select a quest in the list.')
		return
	end
	local map = questieMap()
	if not map then
		E:Print('Quest Log: Questie not found.')
		return
	end
	local ok, frames = pcall(map.GetFramesForQuest, map, questID)
	if not ok or type(frames) ~= 'table' then
		E:Print('Quest Log: Questie has no icons for this quest.')
		return
	end

	local complete = false
	for _, f in pairs(frames) do
		local icon = f.data and f.data.Icon
		if type(icon) == 'string' and icon:find('complete', 1, true) then complete = true break end
	end

	local target, fallback
	for _, f in pairs(frames) do
		if f.UiMapID and f.x and f.y then
			fallback = fallback or f
			local icon = f.data and f.data.Icon
			local isComplete = type(icon) == 'string' and icon:find('complete', 1, true) ~= nil
			if isComplete == complete then target = f break end
		end
	end
	target = target or fallback
	if not target then
		if showSql(questID) then return end
		E:Print('Quest Log: no coordinates in Questie or SQL.')
		return
	end

	local pctX = target.x and (target.x / 100) or nil
	local pctY = target.y and (target.y / 100) or nil
	local opened = openWorldMapAt(target.UiMapID, pctX, pctY)
	if not opened then
		E:Print('Quest Log: failed to open the map.')
	else
		showMapRing(target.UiMapID, pctX, pctY)
	end
end

-- Print RavenCraft DB URL into local chat as ElvUI |Hurl: hyperlink (click → edit box, Ctrl+C).
local function linkQuest()
	local questID = currentQuestID()
	if questID == 0 then
		E:Print('Quest Log: select a quest in the list.')
		return
	end
	local url = string.format('https://database.ravencraft.io/quest/%d', questID)
	local CH = E:GetModule('Chat', true)
	local msg = (CH and CH.PrintURL) and CH:PrintURL(url) or ('|cFFFFFFFF[|Hurl:' .. url .. '|h' .. url .. '|h]|r')
	local cf = DEFAULT_CHAT_FRAME or ChatFrame1
	if cf and cf.AddMessage then
		cf:AddMessage(msg)
	else
		print(url)
	end
end

--------------------------------------------------------------------------------
-- данные
--------------------------------------------------------------------------------

-- На этом клиенте GetQuestLogTitle отдаёт:
--   title, level, tag, isHeader, isCollapsed, suggested, frequency, questID, ...
-- (проверено в живом клиенте, не совпадает с документацией Classic Era).
local function readEntries()
	local out = {}
	local ok, num = pcall(GetNumQuestLogEntries)
	if not ok or not num then return out end
	for i = 1, num do
		local t = { pcall(GetQuestLogTitle, i) }
		if t[1] and t[2] then
			local isHeader = t[5] == true
			local questID = tonumber(t[9]) or 0
			local complete = false
			if questID ~= 0 and type(IsQuestComplete) == 'function' then
				local okc, v = pcall(IsQuestComplete, questID)
				complete = okc and v or false
			end
			out[#out + 1] = {
				index = i, title = t[2], level = t[3], tag = t[4],
				isHeader = isHeader, collapsed = t[6] == true,
				complete = complete, questID = questID,
			}
		end
	end
	return out
end

-- Peek child count for a collapsed header without leaving it expanded.
local function peekCollapsedHeaderCount(headerIndex)
	if not (headerIndex and _G.ExpandQuestHeader and _G.CollapseQuestHeader) then return 0 end
	suppressQuestLogRefresh = true
	pcall(_G.ExpandQuestHeader, headerIndex)
	local count = 0
	local ok, num = pcall(GetNumQuestLogEntries)
	if ok and num then
		for j = headerIndex + 1, num do
			local t = { pcall(GetQuestLogTitle, j) }
			if not (t[1] and t[2]) then break end
			if t[5] == true then break end
			count = count + 1
		end
	end
	pcall(_G.CollapseQuestHeader, headerIndex)
	suppressQuestLogRefresh = false
	return count
end

local function countQuestsUnderHeader(entriesList, headerPos)
	local count = 0
	for j = headerPos + 1, #entriesList do
		if entriesList[j].isHeader then break end
		count = count + 1
	end
	return count
end

local function questKind(questID, index)
	-- Возвращает тип целей: kill | loot | use | mixed | nil
	local types = {}
	local CQL = _G.C_QuestLog
	if CQL and CQL.GetQuestObjectives and questID and questID > 0 then
		local ok, objs = pcall(CQL.GetQuestObjectives, questID)
		if ok and type(objs) == 'table' then
			for _, o in ipairs(objs) do
				if o.type then types[o.type] = true end
			end
		end
	end
	if not next(types) and index then
		local n = (type(GetNumQuestLeaderBoards) == 'function') and select(2, pcall(GetNumQuestLeaderBoards)) or 0
		for i = 1, (tonumber(n) or 0) do
			local _, otype = GetQuestLogLeaderBoard(i, index)
			if otype then types[otype] = true end
		end
	end
	local kill, loot, use = types.monster or types.kill, types.item, types.object
	if kill and loot then return 'mixed' end
	if kill then return 'kill' end
	if loot then return 'loot' end
	if use then return 'use' end
	if next(types) then return 'mixed' end
	return nil
end

local KIND_COLORS = {
	kill  = { 0.45, 0.10, 0.10, 0.16 },
	loot  = { 0.12, 0.24, 0.45, 0.16 },
	use   = { 0.12, 0.35, 0.14, 0.16 },
	mixed = { 0.32, 0.16, 0.42, 0.16 },
}

local function levelColor(level)
	if type(GetQuestDifficultyColor) == 'function' and level and level > 0 then
		local ok, c = pcall(GetQuestDifficultyColor, level)
		if ok and c then return c.r, c.g, c.b end
	end
	return 1, 0.82, 0
end

local function fit(font, text, width)
	font:SetText(text)
	if font:GetStringWidth() <= width then return text end
	local s = text
	while #s > 4 do
		s = s:sub(1, #s - 1)
		font:SetText(s .. '...')
		if font:GetStringWidth() <= width then return s .. '...' end
	end
	return text
end

--------------------------------------------------------------------------------
-- список
--------------------------------------------------------------------------------

local function paintSelection()
	for i = 1, #rows do
		local row = rows[i]
		if row and row:IsShown() and row.entry then
			row.hl:SetShown(selectedIndex == row.entry.index)
		end
	end
end

local function selectQuestEntry(entry)
	if not entry or entry.isHeader then return end
	pcall(SelectQuestLogEntry, entry.index)
	selectedIndex = entry.index
	QL.selectedQuestID = entry.questID
	-- Не полный Refresh: пересборка списка сбрасывает скролл и «прыгает».
	paintSelection()
	refreshDetail()
end

local function refreshList()
	local oldScroll = (listScroll and listScroll.GetVerticalScroll and listScroll:GetVerticalScroll()) or 0

	entries = readEntries()

	-- Fill cache for collapsed zones (client hides children → walk count is 0).
	local needReread = false
	for i, e in ipairs(entries) do
		if e.isHeader and e.collapsed and e.title and headerCounts[e.title] == nil then
			headerCounts[e.title] = peekCollapsedHeaderCount(e.index)
			needReread = true
		end
	end
	if needReread then
		entries = readEntries()
	end

	-- Держим выбор по questID (индексы плывут при collapse/expand и апдейтах лога).
	selectedIndex = 0
	if QL.selectedQuestID and QL.selectedQuestID ~= 0 then
		for _, e in ipairs(entries) do
			if not e.isHeader and e.questID == QL.selectedQuestID then
				selectedIndex = e.index
				break
			end
		end
	end
	if selectedIndex == 0 and GetQuestLogSelection then
		selectedIndex = GetQuestLogSelection() or 0
	end

	-- при первом открытии выбрать первый квест, чтобы Show работал сразу
	if (not selectedIndex or selectedIndex == 0) and not QL.selectedQuestID then
		for _, e in ipairs(entries) do
			if not e.isHeader then
				selectedIndex = e.index
				QL.selectedQuestID = e.questID
				pcall(SelectQuestLogEntry, e.index)
				break
			end
		end
	elseif selectedIndex and selectedIndex > 0 then
		pcall(SelectQuestLogEntry, selectedIndex)
	end

	local y = 2
	for i = 1, #entries do
		local e = entries[i]
		local row = rows[i]
		if not row then
			row = CreateFrame('Button', nil, listContent)
			row:SetHeight(18)
			local hl = row:CreateTexture(nil, 'BACKGROUND')
			hl:SetAllPoints()
			hl:SetTexture((E.media and E.media.normTex) or 'Interface\\Buttons\\WHITE8X8')
			hl:SetVertexColor(1, 1, 1, 0.10)
			hl:Hide()
			row.hl = hl
			local kindBg = row:CreateTexture(nil, 'BACKGROUND')
			kindBg:SetAllPoints()
			kindBg:SetTexture((E.media and E.media.normTex) or 'Interface\\Buttons\\WHITE8X8')
			kindBg:Hide()
			row.kindBg = kindBg
			row.txt = row:CreateFontString(nil, 'OVERLAY')
			row.txt:SetFont(font(), FONT_SMALL, 'OUTLINE')
			row.txt:SetJustifyH('LEFT')
			row.txt:SetWordWrap(false)
			row.txt:SetPoint('LEFT', 4, 0)
			row.txt:SetWidth(LIST_W - 20)
			row:SetScript('OnClick', function(self)
				local entry = self.entry
				if not entry then return end

				-- Shift+клик: чат открыт → ссылка; иначе → вкл/выкл отслеживание (как pfQuest)
				if IsShiftKeyDown and IsShiftKeyDown() and entry.questID and entry.questID ~= 0 and not entry.isHeader then
					if chatEditOpen() then
						local link = string.format('|cffffff00|Hquest:%d:%d|h[%s]|h|r', entry.questID, entry.level or 0, entry.title or '?')
						if ChatEdit_InsertLink then ChatEdit_InsertLink(link) end
					else
						toggleQuestWatch(entry.questID)
					end
					return
				end

				-- Ctrl+клик — тоже отслеживание
				if IsControlKeyDown and IsControlKeyDown() and entry.questID and not entry.isHeader then
					toggleQuestWatch(entry.questID)
					return
				end

				if entry.isHeader then
					if entry.collapsed and _G.ExpandQuestHeader then
						pcall(_G.ExpandQuestHeader, entry.index)
					elseif _G.CollapseQuestHeader then
						pcall(_G.CollapseQuestHeader, entry.index)
					end
					QL:Refresh()
					return
				end

				selectQuestEntry(entry)
			end)
			row:SetScript('OnEnter', function(self)
				local e = self.entry
				if not e or e.isHeader then return end
				GameTooltip:SetOwner(self, 'ANCHOR_RIGHT')
				GameTooltip:AddLine(tostring(e.title or '?'), 1, 1, 1)
				local n = questCount(e.questID, e.index)
				if n > 1 then
					GameTooltip:AddLine(('Shared by %d party members'):format(n), 1, 0.82, 0)
					local holders = questHolders(e.questID, e.index)
					if #holders > 1 then
						GameTooltip:AddLine(table.concat(holders, ', '), 0.7, 0.7, 0.7)
					end
				else
					GameTooltip:AddLine('Only you have this quest', 0.7, 0.7, 0.7)
				end
				GameTooltip:Show()
			end)
			row:SetScript('OnLeave', function() GameTooltip:Hide() end)			rows[i] = row
		end

		row.entry = e
		row:ClearAllPoints()
		row:SetPoint('TOPLEFT', listContent, 'TOPLEFT', 0, -y)
		row:SetPoint('TOPRIGHT', listContent, 'TOPRIGHT', 0, -y)
		row:Show()
		y = y + 18 + 2
		row.hl:SetShown(selectedIndex == e.index)
		-- фон по типу цели больше не используем: цвет даёт иконка на карте
		row.kindBg:Hide()

		if e.isHeader then
			-- Children are omitted from the log while collapsed → use cache then.
			local count = countQuestsUnderHeader(entries, i)
			local key = tostring(e.title or '?')
			if count > 0 then
				headerCounts[key] = count
			elseif e.collapsed then
				count = headerCounts[key] or 0
			else
				headerCounts[key] = 0
			end
			local arrow = e.collapsed and '+' or '-'
			row.txt:SetTextColor(1, 1, 1)
			row.txt:SetFormattedText('%s %s  (%d)', arrow, key, count)
		else
			local r, g, b = levelColor(e.level)
			local tracked = isTracked(e.questID)
			local title = fit(row.txt, tostring(e.title or '?'), LIST_W - 72)
			local prefix = tracked and '|cff59bf59*|r ' or '  '
			-- уровень белый, название — цветом сложности
			local lvl = ('|cffffffff%2d|r'):format(e.level or 0)
			local n = questCount(e.questID, e.index)
			local shared = n > 1 and ('|cffffd100[%d]|r '):format(n) or ''
			local name = ('|cff%02x%02x%02x%s|r'):format(r * 255, g * 255, b * 255, title)
			name = name .. questTagSuffix(e.tag, e.questID)
			if e.complete then
				name = name .. ' |cff59bf59(Complete)|r'
			end
			row.txt:SetTextColor(1, 1, 1)
			row.txt:SetFormattedText('%s%s%s %s', prefix, shared, lvl, name)
		end
	end

	for i = #entries + 1, #rows do rows[i]:Hide() end
	listContent:SetHeight(math.max(y, 1))

	if listScroll and listScroll.SetVerticalScroll then
		local view = listScroll:GetHeight() or 0
		local maxScroll = math.max(0, (listContent:GetHeight() or 0) - view)
		if listScroll.UpdateScrollChildRect then
			pcall(listScroll.UpdateScrollChildRect, listScroll)
		end
		listScroll:SetVerticalScroll(math.min(oldScroll, maxScroll))
	end

	local total = 0
	for _, e in ipairs(entries) do if not e.isHeader then total = total + 1 end end
	frame.count:SetFormattedText('Quests: %d/25', total)

	-- Broadcast after entries are built (empty list on PEW otherwise).
	pcall(broadcastQuests)
end

--------------------------------------------------------------------------------
-- награды (ячейки)
--------------------------------------------------------------------------------

local function makeItemSlot(parent, name)
	local b = CreateFrame('Button', name, parent)
	b:SetSize(SLOT, SLOT)
	b:CreateBackdrop('Default')
	b.icon = b:CreateTexture(nil, 'ARTWORK')
	b.icon:SetPoint('TOPLEFT', 1, -1)
	b.icon:SetPoint('BOTTOMRIGHT', -1, 1)
	b.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
	b.count = b:CreateFontString(nil, 'OVERLAY')
	b.count:SetFont(font(), 10, 'OUTLINE')
	b.count:SetPoint('BOTTOMRIGHT', -1, 1)
	b.count:SetJustifyH('RIGHT')
	b:SetScript('OnEnter', function(self)
		if not self.link and not self.itemID then return end
		GameTooltip:SetOwner(self, 'ANCHOR_RIGHT')
		if self.link then
			GameTooltip:SetHyperlink(self.link)
		elseif self.itemID and GameTooltip.SetItemByID then
			GameTooltip:SetItemByID(self.itemID)
		elseif self.itemID then
			local _, link = GetItemInfo(self.itemID)
			if link then GameTooltip:SetHyperlink(link) end
		end
		GameTooltip:Show()
	end)
	b:SetScript('OnLeave', GameTooltip_Hide)
	-- Shift+LMB: HandleModifiedItemClick (RIDB hooks it). Direct ChatEdit_InsertLink
	-- skipped RIDB and only inserted a chat link.
	b:SetScript('OnClick', function(self)
		if not (IsShiftKeyDown and IsShiftKeyDown()) then return end
		local link = self.link
		if not link and self.itemID and GetItemInfo then
			local _, l = GetItemInfo(self.itemID)
			link = l
		end
		if not link then return end
		if HandleModifiedItemClick then
			HandleModifiedItemClick(link)
		elseif ChatEdit_InsertLink then
			ChatEdit_InsertLink(link)
		end
	end)
	b:Hide()
	return b
end

local function ensureSlots(pool, parent, maxN, prefix)
	for i = 1, maxN do
		if not pool[i] then
			pool[i] = makeItemSlot(parent, 'ElvUI_QuestLog_' .. prefix .. i)
		end
	end
end

local function clearSlots(pool)
	for _, b in ipairs(pool) do
		b:Hide()
		b.link, b.itemID = nil, nil
	end
end

local function fillSlot(btn, info, anchor, x)
	btn:ClearAllPoints()
	btn:SetPoint('BOTTOMLEFT', anchor, 'BOTTOMLEFT', x, 0)
	local tex = info.texture
	if (not tex or tex == '') and info.itemID and GetItemIcon then
		tex = GetItemIcon(info.itemID)
	end
	if type(tex) == 'number' or (type(tex) == 'string' and tex ~= '') then
		btn.icon:SetTexture(tex)
	else
		btn.icon:SetTexture('Interface\\Icons\\INV_Misc_QuestionMark')
	end
	if info.count and info.count > 1 then
		btn.count:SetText(info.count)
	else
		btn.count:SetText('')
	end
	btn.itemID = info.itemID
	btn.link = info.link
	if not btn.link and info.itemID and GetItemInfo then
		local _, link = GetItemInfo(info.itemID)
		btn.link = link
	end
	btn:Show()
end

-- Item objectives for the selected quest (Questie objectives[3] + log otype "item").
local function collectObjectiveItems(questID, index)
	local list, seen = {}, {}

	local function push(itemID, count)
		itemID = tonumber(itemID)
		if not itemID or itemID <= 0 or seen[itemID] then return end
		seen[itemID] = true
		local name, link, texture
		if GetItemInfo then
			local n, l, _, _, _, _, _, _, _, icon = GetItemInfo(itemID)
			name, link, texture = n, l, icon
		end
		if (not texture or texture == '') and GetItemIcon then
			texture = GetItemIcon(itemID)
		end
		list[#list + 1] = {
			itemID = itemID,
			name = name,
			link = link,
			texture = texture,
			count = count or 1,
		}
	end

	-- Questie: objectives[3] = item objective rows { {itemId, ...}, ... }
	local Q = questieDB()
	if Q and questID and questID > 0 and type(Q.QueryQuestSingle) == 'function' then
		local ok, objs = pcall(Q.QueryQuestSingle, questID, 'objectives')
		if ok and type(objs) == 'table' and type(objs[3]) == 'table' then
			for _, row in pairs(objs[3]) do
				if type(row) == 'table' then
					push(row[1], nil)
				end
			end
		end
		if type(Q.GetQuest) == 'function' then
			local okq, q = pcall(Q.GetQuest, Q, questID)
			if okq and type(q) == 'table' and type(q.ObjectiveData) == 'table' then
				for _, od in pairs(q.ObjectiveData) do
					if type(od) == 'table' and od.Type == 'item' then
						push(od.Id, nil)
					end
				end
			end
		end
	end

	-- Match leaderboard counts onto known item IDs by name; discover ids if Questie missed.
	if index and index > 0 and type(GetNumQuestLeaderBoards) == 'function' then
		local okn, num = pcall(GetNumQuestLeaderBoards)
		num = (okn and num) or 0
		for i = 1, num do
			local ok, text, otype, finished, done, required = pcall(GetQuestLogLeaderBoard, i, index)
			if ok and otype == 'item' and type(text) == 'string' then
				local need = tonumber(required)
				local have = tonumber(done)
				if not need then
					local a, b = text:match('(%d+)%s*/%s*(%d+)')
					have, need = tonumber(a), tonumber(b)
				end
				local objName = text:match('^([^:]+)') or text
				objName = objName:gsub('%s+$', '')
				local matched
				for _, info in ipairs(list) do
					if info.name and info.name == objName then
						info.count = need or info.count or 1
						matched = true
						break
					end
				end
				-- No Questie hit: still show a slot if we can resolve the name later via existing ids only.
				if not matched and #list == 0 and objName ~= '' then
					-- keep text-only fallback out; icons need an id
				end
			end
		end
	end

	return list
end

local function layoutObjectiveItemSlots(items)
	if not objItemHost then return 0 end
	ensureSlots(objItemSlots, objItemHost, MAX_OBJ_ITEM_SLOTS, 'ObjItem')
	clearSlots(objItemSlots)
	if not items or #items == 0 then
		objItemHost:SetHeight(1)
		objItemHost:Hide()
		return 0
	end
	local x = 0
	for i = 1, math.min(#items, MAX_OBJ_ITEM_SLOTS) do
		fillSlot(objItemSlots[i], items[i], objItemHost, x)
		objItemSlots[i]:ClearAllPoints()
		objItemSlots[i]:SetPoint('TOPLEFT', objItemHost, 'TOPLEFT', x, 0)
		x = x + SLOT + SLOT_GAP
	end
	objItemHost:SetHeight(SLOT)
	objItemHost:Show()
	return SLOT + 6
end

local function collectRewardItems(questID)
	local guaranteed, choices = {}, {}

	local function push(list, name, texture, count, itemID)
		if not name and not itemID then return end
		local link
		if itemID and GetItemInfo then
			local n, l, _, _, _, _, _, _, _, icon = GetItemInfo(itemID)
			name = name or n
			link = l
			texture = texture or icon
		end
		list[#list + 1] = {
			name = name or ('item ' .. tostring(itemID or '?')),
			texture = texture,
			count = count or 1,
			itemID = itemID,
			link = link,
		}
	end

	local nR = 0
	if type(GetNumQuestLogRewards) == 'function' then
		local ok, n = pcall(GetNumQuestLogRewards)
		if ok and type(n) == 'number' then nR = n end
	end
	for i = 1, nR do
		-- name, texture, count, quality, isUsable, itemID
		local ok, name, texture, count, _, _, itemID = pcall(GetQuestLogRewardInfo, i)
		if ok then push(guaranteed, name, texture, count, itemID) end
	end

	local nC = 0
	if type(GetNumQuestLogChoices) == 'function' then
		local ok, n = pcall(GetNumQuestLogChoices)
		if ok and type(n) == 'number' then nC = n end
	end
	for i = 1, nC do
		local ok, name, texture, count, _, _, itemID = pcall(GetQuestLogChoiceInfo, i)
		if ok then push(choices, name, texture, count, itemID) end
	end

	-- SQL fallback when client returned nothing
	if #guaranteed == 0 and #choices == 0 and questID ~= 0 then
		local d = _G.RavenQuestData and _G.RavenQuestData[questID]
		if d then
			for _, it in ipairs(d.it or {}) do
				push(guaranteed, nil, nil, it[2] or 1, it[1])
			end
			for _, it in ipairs(d.ch or {}) do
				push(choices, nil, nil, it[2] or 1, it[1])
			end
		end
	end

	return guaranteed, choices
end

local function layoutRewardSlots(guaranteed, choices)
	if not rewardHost then return end
	ensureSlots(rewardSlots, rewardHost, MAX_REWARD_SLOTS, 'Reward')
	ensureSlots(choiceSlots, rewardHost, MAX_CHOICE_SLOTS, 'Choice')
	clearSlots(rewardSlots)
	clearSlots(choiceSlots)

	local y = 0
	local hasChoice = #choices > 0
	local hasReward = #guaranteed > 0

	-- снизу вверх: слоты → подпись варианта → (второй блок) → заголовок Rewards
	if hasReward then
		local x = 0
		for i = 1, math.min(#guaranteed, MAX_REWARD_SLOTS) do
			fillSlot(rewardSlots[i], guaranteed[i], rewardHost, x)
			rewardSlots[i]:ClearAllPoints()
			rewardSlots[i]:SetPoint('BOTTOMLEFT', rewardHost, 'BOTTOMLEFT', x, y)
			x = x + SLOT + SLOT_GAP
		end
		y = y + SLOT + 2
		if rewardLabel then
			rewardLabel:ClearAllPoints()
			rewardLabel:SetPoint('BOTTOMLEFT', rewardHost, 'BOTTOMLEFT', 0, y)
			rewardLabel:SetText('You will receive:')
			rewardLabel:Show()
		end
		y = y + 14
	elseif rewardLabel then
		rewardLabel:Hide()
	end

	if hasChoice then
		if hasReward then y = y + 4 end
		local x = 0
		for i = 1, math.min(#choices, MAX_CHOICE_SLOTS) do
			fillSlot(choiceSlots[i], choices[i], rewardHost, x)
			choiceSlots[i]:ClearAllPoints()
			choiceSlots[i]:SetPoint('BOTTOMLEFT', rewardHost, 'BOTTOMLEFT', x, y)
			x = x + SLOT + SLOT_GAP
		end
		y = y + SLOT + 2
		if choiceLabel then
			choiceLabel:ClearAllPoints()
			choiceLabel:SetPoint('BOTTOMLEFT', rewardHost, 'BOTTOMLEFT', 0, y)
			choiceLabel:SetText('You will be able to choose one of these rewards:')
			choiceLabel:Show()
		end
		y = y + 14
	elseif choiceLabel then
		choiceLabel:Hide()
	end

	if hasChoice or hasReward then
		y = y + 4
		if rewardsHeader then
			rewardsHeader:ClearAllPoints()
			rewardsHeader:SetPoint('BOTTOMLEFT', rewardHost, 'BOTTOMLEFT', 0, y)
			rewardsHeader:SetText('Rewards')
			rewardsHeader:Show()
		end
		y = y + 18
	elseif rewardsHeader then
		rewardsHeader:Hide()
	end

	rewardHost:SetHeight(math.max(y, 1))
	rewardHost:SetShown(hasReward or hasChoice)
end

--------------------------------------------------------------------------------
-- детали
--------------------------------------------------------------------------------

refreshDetail = function()
	local index = selectedIndex
	if not index or index == 0 then
		detailTitle:SetText('')
		detailText:SetText('|cff8c8c94Select a quest on the left.|r')
		if rewardText then rewardText:Hide() end
		if rewardHost then rewardHost:Hide() end
		if rewardLabel then rewardLabel:Hide() end
		if choiceLabel then choiceLabel:Hide() end
		if rewardsHeader then rewardsHeader:Hide() end
		clearSlots(rewardSlots)
		clearSlots(choiceSlots)
		layoutObjectiveItemSlots(nil)
		if shareBtn then shareBtn:Disable() end
		return
	end
	local t = { pcall(GetQuestLogTitle, index) }
	if not t[1] or not t[2] then
		detailTitle:SetText('')
		detailText:SetText('')
		return
	end

	local r, g, b = levelColor(t[3])
	local titleLine = ('|cff%02x%02x%02x%s|r'):format(r * 255, g * 255, b * 255, t[2] or '?')
	local qid = tonumber(t[9]) or 0
	titleLine = titleLine .. questTagSuffix(t[4], qid)
	detailTitle:SetText(titleLine)

	local out, objOnly = {}, {}
	local desc, objectives = GetQuestLogQuestText()
	if objectives and objectives ~= '' then
		local line = '|cffe6b333' .. objectives .. '|r'
		out[#out + 1] = line
		objOnly[#objOnly + 1] = line
	end

	local n = 0
	if type(GetNumQuestLeaderBoards) == 'function' then
		local ok, num = pcall(GetNumQuestLeaderBoards)
		if ok and type(num) == 'number' then n = num end
	end
	if n > 0 then
		out[#out + 1] = ''
		objOnly[#objOnly + 1] = ''
		for i = 1, n do
			local ok, text, otype, finished, done, required = pcall(GetQuestLogLeaderBoard, i, index)
			if ok and text then
				local line = tostring(text)
				if required and required > 0 then line = line .. (' (%d/%d)'):format(done or 0, required) end
				if finished then line = line .. ' |cff59bf59(Complete)|r' end
				out[#out + 1] = line
				objOnly[#objOnly + 1] = line
			end
		end
	end

	-- Measure objectives block height, then place item icons under that list.
	detailText:SetText(table.concat(objOnly, '\n'))
	local objH = detailText:GetStringHeight() or 0
	local objItems = collectObjectiveItems(qid, index)
	local objBlock = layoutObjectiveItemSlots(objItems)
	if objItemHost then
		objItemHost:ClearAllPoints()
		objItemHost:SetPoint('TOPLEFT', detailText, 'TOPLEFT', 0, -(objH + 6))
	end

	-- как в pfQuest: явный заголовок Description, потом текст
	if desc and desc ~= '' then
		out[#out + 1] = ''
		-- Spacer so Description starts below the icon row (~12px per blank line).
		if objBlock > 0 then
			local need = math.ceil((objBlock + 10) / 12)
			for _ = 1, need do
				out[#out + 1] = ' '
			end
		end
		out[#out + 1] = '|cffffd200Description|r'
		out[#out + 1] = ''
		out[#out + 1] = desc
	end

	detailText:SetText(table.concat(out, '\n'))
	local textH = detailText:GetStringHeight() or 0
	local totalH = math.max(textH, objH + objBlock + 8) + 4
	if detailContent then
		detailContent:SetHeight(math.max(totalH, 1))
	else
		detailText:GetParent():SetHeight(math.max(totalH, 1))
	end

	-- Enable Share when the client says this quest is pushable.
	if shareBtn then
		SelectQuestLogEntry(index)
		local okPush, canPush = pcall(GetQuestLogPushable)
		if okPush and canPush then
			shareBtn:Enable()
		else
			shareBtn:Disable()
		end
	end

	local questID = tonumber(t[9]) or 0
	local lines = {}
	if questID ~= 0 then
		if type(_G.GetQuestLogRewardXP) == 'function' then
			local ok, xp = pcall(_G.GetQuestLogRewardXP, questID)
			if ok and type(xp) == 'number' and xp > 0 then
				lines[#lines + 1] = ('XP: %d'):format(xp)
			end
		end
		if type(_G.GetQuestLogRewardMoney) == 'function' then
			local ok, money = pcall(_G.GetQuestLogRewardMoney, questID)
			if ok and type(money) == 'number' and money > 0 then
				lines[#lines + 1] = 'Money: ' .. (type(GetCoinTextureString) == 'function' and GetCoinTextureString(money) or tostring(money))
			end
		end
		if #lines == 0 then
			local d = _G.RavenQuestData and _G.RavenQuestData[questID]
			if d then
				if d.x and d.x > 0 then lines[#lines + 1] = ('XP: %d'):format(d.x) end
				if d.m and d.m > 0 then
					lines[#lines + 1] = 'Money: ' .. (type(GetCoinTextureString) == 'function' and GetCoinTextureString(d.m) or tostring(d.m))
				end
			end
		end
	end

	if rewardText then
		if #lines > 0 then
			rewardText:SetText(table.concat(lines, '\n'))
			rewardText:Show()
		else
			rewardText:SetText('')
			rewardText:Hide()
		end
	end

	local guaranteed, choices = collectRewardItems(questID)
	layoutRewardSlots(guaranteed, choices)
end

--------------------------------------------------------------------------------
-- окно
--------------------------------------------------------------------------------

local function elvButton(parent, text, width)
	local b = CreateFrame('Button', nil, parent, 'UIPanelButtonTemplate')
	b:SetSize(width, 20)
	if S and S.HandleButton then
		pcall(S.HandleButton, S, b)
	else
		b:SetText(text)
	end
	if b.SetText then b:SetText(text) end
	return b
end

function QL:Create()
	if frame then return end

	frame = CreateFrame('Frame', 'ElvUI_QuestLog', E.UIParent)
	frame:SetSize(W, H)
	frame:SetPoint('CENTER')
	frame:SetFrameStrata('DIALOG')
	frame:CreateBackdrop('Transparent')
	frame:SetMovable(true)
	frame:EnableMouse(true)
	frame:RegisterForDrag('LeftButton')
	frame:SetScript('OnDragStart', frame.StartMoving)
	frame:SetScript('OnDragStop', frame.StopMovingOrSizing)
	frame:Hide()

	-- ESC закрывает окно
	if type(UISpecialFrames) == 'table' then
		local found = false
		for _, name in ipairs(UISpecialFrames) do
			if name == 'ElvUI_QuestLog' then found = true break end
		end
		if not found then table.insert(UISpecialFrames, 'ElvUI_QuestLog') end
	end

	frame.title = frame:CreateFontString(nil, 'OVERLAY')
	frame.title:SetFont(font(), 13, 'OUTLINE')
	frame.title:SetPoint('TOP', 0, -6)
	frame.title:SetText('Quest Log')

	-- UIPanelCloseButton ≈32×32: HandleCloseButton expects that size (HitRectInsets
	-- 6/6/7/7 on a 16×16 button leave a ~4×2 hitbox — looks/feels tiny).
	frame.close = CreateFrame('Button', nil, frame, 'UIPanelCloseButton')
	frame.close:SetPoint('TOPRIGHT', 2, 2)
	if S and S.HandleCloseButton then
		pcall(S.HandleCloseButton, S, frame.close)
	end
	frame.close:SetScript('OnClick', function() frame:Hide() end)

	frame.count = frame:CreateFontString(nil, 'OVERLAY')
	frame.count:SetFont(font(), FONT_SMALL, 'OUTLINE')
	frame.count:SetPoint('TOPRIGHT', -10, -(HEADER + 4))
	frame.count:SetTextColor(1, 1, 1)
	frame.count:SetText('Quests: 0/25')

	local bodyTop = HEADER + SUB + 6
	local bodyBottom = FOOT + 6

	-- левая панель
	local left = CreateFrame('Frame', nil, frame)
	left:SetPoint('TOPLEFT', 6, -bodyTop)
	left:SetPoint('BOTTOMLEFT', 6, bodyBottom)
	left:SetWidth(LIST_W)
	left:CreateBackdrop('Transparent')

	listScroll = CreateFrame('ScrollFrame', nil, left, 'UIPanelScrollFrameTemplate')
	listScroll:SetPoint('TOPLEFT', 4, -4)
	listScroll:SetPoint('BOTTOMRIGHT', -22, 4)
	listContent = CreateFrame('Frame', nil, listScroll)
	listContent:SetSize(LIST_W - 30, 1)
	listScroll:SetScrollChild(listContent)

	-- правая панель
	local right = CreateFrame('Frame', nil, frame)
	right:SetPoint('TOPLEFT', left, 'TOPRIGHT', GAP, 0)
	right:SetPoint('BOTTOMRIGHT', -6, bodyBottom)
	right:CreateBackdrop('Transparent')

	detailTitle = right:CreateFontString(nil, 'OVERLAY')
	detailTitle:SetFont(font(), 13, 'OUTLINE')
	detailTitle:SetJustifyH('LEFT')
	detailTitle:SetPoint('TOPLEFT', 8, -6)
	detailTitle:SetPoint('TOPRIGHT', -8, -6)
	detailTitle:SetText('')

	-- Show under title (left); Link on the right edge of the detail pane.
	showBtn = elvButton(right, 'Show', 64)
	showBtn:SetPoint('TOPLEFT', 8, -26)
	showBtn:SetScript('OnClick', showOnMap)

	linkBtn = elvButton(right, 'Link', 64)
	linkBtn:SetPoint('TOPRIGHT', -8, -26)
	linkBtn:SetScript('OnClick', linkQuest)

	-- блок наград внизу правой панели (ячейки + XP/money справа)
	rewardHost = CreateFrame('Frame', nil, right)
	rewardHost:SetPoint('BOTTOMLEFT', 8, 8)
	rewardHost:SetPoint('BOTTOMRIGHT', -8, 8)
	rewardHost:SetHeight(1)
	rewardHost:Hide()

	rewardsHeader = rewardHost:CreateFontString(nil, 'OVERLAY')
	rewardsHeader:SetFont(font(), 13, 'OUTLINE')
	rewardsHeader:SetTextColor(1, 0.82, 0.2)
	rewardsHeader:SetJustifyH('LEFT')
	rewardsHeader:Hide()

	rewardLabel = rewardHost:CreateFontString(nil, 'OVERLAY')
	rewardLabel:SetFont(font(), FONT_SMALL, 'OUTLINE')
	rewardLabel:SetTextColor(0.95, 0.85, 0.45)
	rewardLabel:SetJustifyH('LEFT')
	rewardLabel:Hide()

	choiceLabel = rewardHost:CreateFontString(nil, 'OVERLAY')
	choiceLabel:SetFont(font(), FONT_SMALL, 'OUTLINE')
	choiceLabel:SetTextColor(0.95, 0.85, 0.45)
	choiceLabel:SetJustifyH('LEFT')
	choiceLabel:Hide()

	rewardText = right:CreateFontString(nil, 'OVERLAY')
	rewardText:SetFont(font(), FONT_SMALL, 'OUTLINE')
	rewardText:SetJustifyH('RIGHT')
	rewardText:SetPoint('BOTTOMRIGHT', -8, 8)
	rewardText:SetText('')
	rewardText:SetTextColor(0.95, 0.85, 0.45)

	local dscroll = CreateFrame('ScrollFrame', nil, right, 'UIPanelScrollFrameTemplate')
	dscroll:SetPoint('TOPLEFT', 4, -50)
	-- запас снизу под Rewards + 1–2 подписи + слоты
	dscroll:SetPoint('BOTTOMRIGHT', -22, 120)

	detailContent = CreateFrame('Frame', nil, dscroll)
	detailContent:SetSize(320, 1)
	dscroll:SetScrollChild(detailContent)

	detailText = detailContent:CreateFontString(nil, 'OVERLAY')
	detailText:SetFont(font(), FONT_SMALL, 'OUTLINE')
	detailText:SetJustifyH('LEFT')
	detailText:SetWordWrap(true)
	detailText:SetNonSpaceWrap(true)
	detailText:SetPoint('TOPLEFT', 2, -2)
	detailText:SetWidth(310)

	-- Required objective item icons (from Questie), under the objective list.
	objItemHost = CreateFrame('Frame', nil, detailContent)
	objItemHost:SetPoint('TOPLEFT', detailText, 'TOPLEFT', 0, -20)
	objItemHost:SetSize(310, SLOT)
	objItemHost:Hide()

	-- нижние кнопки: Abandon / Share
	local footer = CreateFrame('Frame', nil, frame)
	footer:SetPoint('BOTTOMLEFT', 6, 6)
	footer:SetPoint('BOTTOMRIGHT', -6, 6)
	footer:SetHeight(20)

	local abandon = elvButton(footer, (_G.ABANDON_QUEST_ABBREV or 'Abandon'), 84)
	abandon:SetPoint('LEFT', 0, 0)
	abandon:SetScript('OnClick', function()
		local idx = GetQuestLogSelection()
		if not idx or idx <= 0 then return end
		SelectQuestLogEntry(idx)
		local t = { pcall(GetQuestLogTitle, idx) }
		local questID = (t[1] and tonumber(t[9])) or currentQuestID()
		local title = (t[1] and t[2]) or ''
		armAbandonDelete(questID, title)
		-- Сток Blizzard confirm (MailRecipient больше не жмёт Accept на ABANDON_*).
		if _G.QuestLogFrameAbandonButton then
			_G.QuestLogFrameAbandonButton:Click()
		elseif type(_G.SetAbandonQuest) == 'function' and _G.StaticPopup_Show then
			_G.SetAbandonQuest()
			local name = (type(_G.GetAbandonQuestName) == 'function' and _G.GetAbandonQuestName()) or title
			if name and name ~= '' then
				_G.StaticPopup_Show('ABANDON_QUEST', name)
			end
		end
	end)

	shareBtn = elvButton(footer, 'Share', 70)
	shareBtn:SetPoint('LEFT', abandon, 'RIGHT', 4, 0)
	shareBtn:Disable()
	shareBtn:SetScript('OnClick', function()
		local idx = selectedIndex or GetQuestLogSelection()
		if not (idx and idx > 0) then return end
		SelectQuestLogEntry(idx)
		local ok, can = pcall(GetQuestLogPushable)
		if not (ok and can) then return end
		-- Stock QuestFramePushQuestButton is often disabled while the frame is hidden.
		-- XML OnClick is QuestLogPushQuest() with no args after SelectQuestLogEntry.
		if type(QuestLogPushQuest) == 'function' then
			pcall(QuestLogPushQuest)
		elseif _G.QuestFramePushQuestButton then
			_G.QuestFramePushQuestButton:Enable()
			_G.QuestFramePushQuestButton:Click()
		end
	end)

	if E.CreateMover then
		pcall(E.CreateMover, E, frame, 'QuestLogMover', 'Quest Log', nil, nil, nil, 'ALL,GENERAL')
	end

	self.frame = frame
end

function QL:Refresh()
	self:Create()
	refreshList()
	refreshDetail()
end

function QL:Toggle()
	local ok, err = pcall(function()
		self:Create()
		if frame:IsShown() then
			frame:Hide()

		else
			self:Refresh()
			frame:Show()
		end
	end)
	if not ok then
		E:Print('QuestLog: ' .. tostring(err))
		-- чтобы L не оставался пустым: показываем стандартный журнал
		if _G.QuestLogFrame then
			_G.QuestLogFrame:Show()
		end
	end
end

function QL:SyncDebug()
	local names = {}
	for sender, set in pairs(peerQuests) do
		local n = 0
		for _ in pairs(set) do n = n + 1 end
		names[#names + 1] = sender .. '(' .. n .. ')'
	end
	E:Print('QL sync: group=' .. tostring(IsInGroup()) .. ' peers=' .. #names .. ' recv=' .. tostring(commCount) .. ' [' .. table.concat(names, ', ') .. ']')
end

function QL:Initialize()
	if _G.C_ChatInfo and _G.C_ChatInfo.RegisterAddonMessagePrefix then
		pcall(_G.C_ChatInfo.RegisterAddonMessagePrefix, 'RQL1')
	end
	local ev = CreateFrame('Frame')
	for _, name in ipairs({
		'QUEST_LOG_UPDATE', 'QUEST_ACCEPTED', 'QUEST_REMOVED', 'QUEST_WATCH_UPDATE',
		'CHAT_MSG_ADDON', 'GROUP_ROSTER_UPDATE', 'PLAYER_ENTERING_WORLD', 'UNIT_QUEST_LOG_CHANGED',
	}) do
		ev:RegisterEvent(name)
	end
	ev:SetScript('OnEvent', function(_, event, a1, a2, a3, a4)
		if suppressQuestLogRefresh then return end
		if event == 'CHAT_MSG_ADDON' then
			onQuestComm(a1, a2, a4)
			if frame and frame:IsShown() then QL:Refresh() end
			return
		end
		if event == 'GROUP_ROSTER_UPDATE' then
			if not (IsInGroup and IsInGroup()) then peerQuests = {} end
		end
		-- Party member quest log changes (pfUI-style refresh trigger).
		if event == 'UNIT_QUEST_LOG_CHANGED' then
			if frame and frame:IsShown() then QL:Refresh() end
			return
		end
		if event == 'QUEST_REMOVED' or event == 'QUEST_ACCEPTED' then
			-- Stale zone totals after accept/abandon.
			wipe(headerCounts)
		end
		if event == 'QUEST_REMOVED' or event == 'QUEST_LOG_UPDATE' then
			pcall(tryOfferAbandonDelete)
		end
		if frame and frame:IsShown() then
			QL:Refresh()
		else
			-- Keep RQL1 peers warm even if the window is closed.
			pcall(function()
				if not entries or #entries == 0 then
					-- entries empty until first refreshList; force a quiet rebuild
					QL:Create()
					if refreshList then refreshList() end
				else
					broadcastQuests()
				end
			end)
		end
	end)

	-- Prefill dialog so E:StaticPopup_Show finds the key (предметы после отмены).
	E.PopupDialogs.ELVUI_QUEST_ABANDON_DELETE = {
		text = 'Удалить предметы отменённого квеста?',
		button1 = 'Да',
		button2 = 'Нет',
		timeout = 0,
		whileDead = 1,
		hideOnEscape = 1,
		preferredIndex = 3,
		OnAccept = function() end,
	}

	if _G.ToggleQuestLog then _G.ToggleQuestLog = function() QL:Toggle() end end
	if _G.ToggleQuestLogFrame then _G.ToggleQuestLogFrame = function() QL:Toggle() end end

	local blizz = _G.QuestLogFrame
	if blizz then
		blizz:HookScript('OnShow', function(self)
			self:Hide()
			local ok, err = pcall(function()
				if frame and frame:IsShown() then
					frame:Hide()

				else
					QL:Refresh()
					frame:Show()
				end
			end)
			if not ok then
				E:Print('QuestLog: ' .. tostring(err))
				self:Show()
			end
		end)
	end

	self:Create()
	-- ESC: map first while quest log is open (hooks WorldMap OnShow/OnHide).
	hookCloseSpecialWindows()
	hookQuestLogReturnOnMapHide()
end

E:RegisterModule('ElvUI_QuestLog')

SLASH_QLSYNC1 = '/qlsync'
SlashCmdList['QLSYNC'] = function() QL:SyncDebug() end

SLASH_QUESTLOG1 = '/ql'
SlashCmdList['QUESTLOG'] = function() QL:Toggle() end
































