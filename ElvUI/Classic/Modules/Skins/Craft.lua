local E, L, V, P, G = unpack(ElvUI)
local S = E:GetModule('Skins')

local _G = _G
local strfind, strlower, strupper = strfind, strlower, strupper
local unpack, select = unpack, select
local ipairs, wipe, tonumber = ipairs, wipe, tonumber
local format = format
local CreateFrame = CreateFrame
local GetItemInfo = GetItemInfo
local GetNumCrafts = GetNumCrafts
local GetCraftInfo = GetCraftInfo
local GetCraftNumReagents = GetCraftNumReagents
local GetItemQualityColor = GetItemQualityColor
local GetCraftItemLink = GetCraftItemLink
local GetCraftReagentInfo = GetCraftReagentInfo
local GetCraftReagentItemLink = GetCraftReagentItemLink
local GetCraftSelectionIndex = GetCraftSelectionIndex
local GetCraftButtonToken = GetCraftButtonToken
local GetCraftName = GetCraftName
local SelectCraft = SelectCraft
local SetPortraitTexture = SetPortraitTexture
local CraftOnlyShowMakeable = CraftOnlyShowMakeable
local UnitExists = UnitExists
local UnitLevel = UnitLevel
local GameTooltip = GameTooltip
local hooksecurefunc = hooksecurefunc
local pcall = pcall
local FauxScrollFrame_Update = FauxScrollFrame_Update
local FauxScrollFrame_GetOffset = FauxScrollFrame_GetOffset
local FauxScrollFrame_SetOffset = FauxScrollFrame_SetOffset
local math_max, math_min = math.max, math.min
local SendChatMessage = SendChatMessage
local IsShiftKeyDown = IsShiftKeyDown
local ChatEdit_InsertLink = ChatEdit_InsertLink
local ChatEdit_GetActiveWindow = ChatEdit_GetActiveWindow

-- Тот же формат, что TradeSkill: широкий список, галки, поиск, ПКМ по реагенту.
-- Beast Training — отдельный Craft UI: без Cooking-фильтров; сверху Available/Unavailable/Already known.
local DISPLAYED = 18
local ROW_HEIGHT = 16
local STOCK_DISPLAYED = 8

-- Same defaults as ClassTrainer: Available+Unavailable on, Already known off.
local beastFilter = {
	available = true,
	unavailable = true,
	used = false,
}
local beastFiltered = {}

local function isBeastTrainingCraftUI()
	local name = GetCraftName and GetCraftName()
	if type(name) == 'string' then
		local l = strlower(name)
		if l == 'beast training' or strfind(l, 'beast training', 1, true) then
			return true
		end
	end
	local title = _G.CraftFrameTitleText and _G.CraftFrameTitleText:GetText()
	if type(title) == 'string' then
		local l = strlower(title)
		if l == 'beast training' or strfind(l, 'beast training', 1, true) then
			return true
		end
	end
	-- Raven: GetCraftButtonToken() → USE, кнопка часто «Train».
	local token = GetCraftButtonToken and GetCraftButtonToken()
	if type(token) == 'string' and strupper(token) == 'USE' then
		local n = GetNumCrafts and GetNumCrafts() or 0
		if n > 0 then
			for c = 1, math_min(n, 8) do
				local nm = GetCraftInfo(c)
				if nm and (nm == 'Growl' or nm == 'Great Stamina' or nm == 'Natural Armor' or strfind(nm, 'Resistance', 1, true)) then
					return true
				end
			end
		end
	end
	local btn = _G.CraftCreateButton
	local text = btn and btn.GetText and btn:GetText()
	if type(text) == 'string' then
		local l = strlower(text)
		if l == 'use' or l == 'train' then
			local n = GetNumCrafts and GetNumCrafts() or 0
			if n > 0 then
				local _, _, _, _, _, tpCost = GetCraftInfo(1)
				if tpCost ~= nil then
					return true
				end
			end
		end
	end
	return false
end

local function setRavenCraftExtras(enabled)
	local frame = _G.CraftFrame
	if not frame then return end
	local show = enabled and true or false
	if frame._ravenSkillUp then frame._ravenSkillUp:SetShown(show) end
	if frame._ravenMakeable then frame._ravenMakeable:SetShown(show) end
	if frame._ravenSearch then frame._ravenSearch:SetShown(show) end
	if frame._ravenAnnounce then frame._ravenAnnounce:SetShown(show) end
	-- Beast filter bar stays hidden until a non-recursive list path is ready (L-46).
	if frame._ravenBeastFilters then frame._ravenBeastFilters:Hide() end
	-- Keep 18 list rows for Beast Training too (stock CraftFrame_Update reads CRAFTS_DISPLAYED).
	-- Do not hide Craft9–18: that forced the old 8-row cap.
	_G.CRAFTS_DISPLAYED = DISPLAYED
end

-- Raven craftType: none = not known yet, used = already known. Level gate → unavailable.
local function beastServiceType(craftIndex)
	local _, _, craftType, _, _, _, requiredLevel = GetCraftInfo(craftIndex)
	if craftType == 'header' then return 'header' end
	if craftType == 'used' then return 'used' end
	local petLevel = (UnitExists('pet') and UnitLevel('pet')) or 0
	if (requiredLevel or 0) > petLevel then
		return 'unavailable'
	end
	return 'available'
end

local function beastFilterConf()
	local db = E.db.ravenCraft
	if not db then
		db = {}
		E.db.ravenCraft = db
	end
	if not db.beast then
		db.beast = {
			available = true,
			unavailable = true,
			used = false,
		}
	end
	return db.beast
end

local function syncBeastFilterFromDB()
	local db = beastFilterConf()
	beastFilter.available = db.available ~= false
	beastFilter.unavailable = db.unavailable ~= false
	beastFilter.used = db.used and true or false
end

local function buildBeastFiltered()
	wipe(beastFiltered)
	local n = GetNumCrafts() or 0
	for i = 1, n do
		local kind = beastServiceType(i)
		if kind == 'header' then
			beastFiltered[#beastFiltered + 1] = i
		elseif kind == 'used' then
			if beastFilter.used then beastFiltered[#beastFiltered + 1] = i end
		elseif kind == 'unavailable' then
			if beastFilter.unavailable then beastFiltered[#beastFiltered + 1] = i end
		else
			if beastFilter.available then beastFiltered[#beastFiltered + 1] = i end
		end
	end
end

local function craft_SetSubTextColor(craftButton, r, g, b)
	if _G.Craft_SetSubTextColor then
		_G.Craft_SetSubTextColor(craftButton, r, g, b)
		return
	end
	local sub = _G[craftButton:GetName() .. 'SubText']
	if sub then sub:SetTextColor(r, g, b) end
end

local beastUpdating = false

local function beastCraftUpdateInner()
	local CraftFrame = _G.CraftFrame
	if not CraftFrame then return end

	SetPortraitTexture(_G.CraftFramePortrait, 'player')
	if _G.CraftFrameTitleText then
		_G.CraftFrameTitleText:SetText(GetCraftName and GetCraftName() or 'Beast Training')
	end
	if _G.CraftCreateButton and GetCraftButtonToken then
		local tok = GetCraftButtonToken()
		_G.CraftCreateButton:SetText((_G[tok]) or tok or 'Train')
	end

	-- No profession rank bar on Beast Training.
	if _G.CraftRankFrame then _G.CraftRankFrame:Hide() end
	if _G.CraftSkillBorderLeft then _G.CraftSkillBorderLeft:Hide() end
	if _G.CraftSkillBorderRight then _G.CraftSkillBorderRight:Hide() end

	buildBeastFiltered()
	local numCrafts = #beastFiltered
	local displayed = _G.CRAFTS_DISPLAYED or STOCK_DISPLAYED
	local skillHeight = _G.CRAFT_SKILL_HEIGHT or ROW_HEIGHT
	local craftOffset = FauxScrollFrame_GetOffset(_G.CraftListScrollFrame) or 0

	if numCrafts == 0 then
		if _G.CraftName then _G.CraftName:Hide() end
		if _G.CraftRequirements then _G.CraftRequirements:Hide() end
		if _G.CraftIcon then _G.CraftIcon:Hide() end
		if _G.CraftReagentLabel then _G.CraftReagentLabel:Hide() end
		if _G.CraftDescription then _G.CraftDescription:Hide() end
		if _G.CraftCost then _G.CraftCost:Hide() end
		for i = 1, (_G.MAX_CRAFT_REAGENTS or 8) do
			local r = _G['CraftReagent' .. i]
			if r then r:Hide() end
		end
		if _G.CraftDetailScrollFrameScrollBar then _G.CraftDetailScrollFrameScrollBar:Hide() end
		if _G.CraftListScrollFrame then _G.CraftListScrollFrame:Hide() end
		for i = 1, displayed do
			local b = _G['Craft' .. i]
			if b then b:Hide() end
		end
		if _G.CraftHighlightFrame then _G.CraftHighlightFrame:Hide() end
		if _G.Craft_UpdateTrainingPoints then _G.Craft_UpdateTrainingPoints() end
		return
	end

	if _G.CraftName then _G.CraftName:Show() end
	if _G.CraftRequirements then _G.CraftRequirements:Show() end
	if _G.CraftIcon then _G.CraftIcon:Show() end
	if _G.CraftDescription then _G.CraftDescription:Show() end
	if _G.CraftListScrollFrame then _G.CraftListScrollFrame:Show() end
	if _G.CraftCollapseAllButton then _G.CraftCollapseAllButton:Enable() end

	FauxScrollFrame_Update(_G.CraftListScrollFrame, numCrafts, displayed, skillHeight, nil, nil, nil, _G.CraftHighlightFrame, 293, 316)
	if _G.CraftHighlightFrame then _G.CraftHighlightFrame:Hide() end

	local typeColor = _G.CraftTypeColor or {}
	local costOffset = _G.CRAFT_COST_OFFSET or -15
	local subOffset = _G.CRAFT_SUBTEXT_OFFSET or 10
	local textWidth = _G.CRAFT_TEXT_WIDTH or 290
	local parens = _G.PARENS_TEMPLATE or '(%s)'
	local tpFmt = _G.TRAINER_LIST_TP or '%d TP'

	for i = 1, displayed do
		local row = craftOffset + i
		local craftIndex = beastFiltered[row]
		local craftButton = _G['Craft' .. i]
		local craftButtonSubText = _G['Craft' .. i .. 'SubText']
		local craftButtonCost = _G['Craft' .. i .. 'Cost']
		local craftButtonText = _G['Craft' .. i .. 'Text']
		if craftButton and craftIndex then
			local craftName, craftSubSpellName, craftType, numAvailable, isExpanded, trainingPointCost, requiredLevel = GetCraftInfo(craftIndex)
			if _G.CraftListScrollFrame and _G.CraftListScrollFrame:IsVisible() then
				craftButton:SetWidth(293)
				if trainingPointCost == nil and craftButtonText then craftButtonText:SetWidth(290) end
			else
				craftButton:SetWidth(323)
				if trainingPointCost == nil and craftButtonText then craftButtonText:SetWidth(320) end
			end
			if craftButtonCost then craftButtonCost:SetPoint('RIGHT', costOffset, 0) end
			local color = typeColor[craftType] or typeColor.none or { r = 0.25, g = 0.75, b = 0.25 }
			if craftButton.SetNormalFontObject and color.font then
				craftButton:SetNormalFontObject(color.font)
			elseif craftButtonText then
				craftButtonText:SetTextColor(color.r, color.g, color.b)
			end
			if craftButtonCost then craftButtonCost:SetTextColor(color.r, color.g, color.b) end
			craft_SetSubTextColor(craftButton, color.r, color.g, color.b)
			craftButton:SetID(craftIndex)
			craftButton:Show()

			if craftType == 'header' then
				craftButton:SetText(craftName)
				if craftButtonSubText then craftButtonSubText:SetText('') end
				if craftButtonText then craftButtonText:SetWidth(0) end
				craftButton:SetNormalTexture(isExpanded and 'Interface\\Buttons\\UI-MinusButton-Up' or 'Interface\\Buttons\\UI-PlusButton-Up')
				local hl = _G['Craft' .. i .. 'Highlight']
				if hl then hl:SetTexture('Interface\\Buttons\\UI-PlusButton-Hilight') end
				craftButton:UnlockHighlight()
			else
				craftButton:SetNormalTexture('')
				local hl = _G['Craft' .. i .. 'Highlight']
				if hl then hl:SetTexture('') end
				if (numAvailable or 0) == 0 then
					craftButton:SetText(' ' .. (craftName or ''))
				else
					craftButton:SetText(' ' .. (craftName or '') .. ' [' .. numAvailable .. ']')
				end
				if craftSubSpellName and craftSubSpellName ~= '' then
					if craftButtonSubText then craftButtonSubText:SetText(format(parens, craftSubSpellName)) end
					if craftButtonText then craftButtonText:SetWidth(0) end
				else
					if craftButtonSubText then craftButtonSubText:SetText('') end
					if craftButtonText then craftButtonText:SetWidth(textWidth) end
				end
				if craftButtonCost then
					if trainingPointCost and trainingPointCost > 0 then
						craftButtonCost:SetText(format(tpFmt, trainingPointCost))
					else
						craftButtonCost:SetText('')
					end
				end
				if craftButtonSubText and craftButtonText then
					craftButtonSubText:SetPoint('LEFT', craftButtonText, 'RIGHT', subOffset, 0)
				end
				if GetCraftSelectionIndex and GetCraftSelectionIndex() == craftIndex then
					if _G.CraftHighlightFrame then
						_G.CraftHighlightFrame:SetPoint('TOPLEFT', craftButton, 'TOPLEFT', 0, 0)
						_G.CraftHighlightFrame:Show()
					end
					craft_SetSubTextColor(craftButton, 1, 1, 1)
					if craftButtonCost then craftButtonCost:SetTextColor(1, 1, 1) end
					craftButton:LockHighlight()
				else
					craftButton:UnlockHighlight()
				end
			end
		elseif craftButton then
			craftButton:Hide()
		end
	end

	if _G.Craft_UpdateTrainingPoints then _G.Craft_UpdateTrainingPoints() end
	if _G.CraftExpandButtonFrame then _G.CraftExpandButtonFrame:Hide() end
	for i = 1, displayed do
		local t = _G['Craft' .. i .. 'Text']
		if t then t:SetPoint('TOPLEFT', _G['Craft' .. i], 'TOPLEFT', 3, 0) end
	end

	-- Do NOT call CraftFrame_SetSelection here: it re-enters CraftFrame_Update → STACK_OVERFLOW.
end

local function beastCraftUpdate()
	if beastUpdating then return end
	beastUpdating = true
	local ok, err = pcall(beastCraftUpdateInner)
	beastUpdating = false
	if not ok and _G.geterrorhandler then
		_G.geterrorhandler()(tostring(err))
	end
end

local function createBeastFilters(frame)
	if frame._ravenBeastFilters then return end
	syncBeastFilterFromDB()

	local bar = CreateFrame('Frame', 'ElvUI_RavenCraft_BeastFilters', frame)
	bar:SetPoint('TOPLEFT', frame, 'TOPLEFT', 20, -42)
	bar:SetSize(480, 24)
	bar:Hide()

	local function makeCheck(name, label, key, x)
		local cb = CreateFrame('CheckButton', name, bar, 'UICheckButtonTemplate')
		cb:Size(24, 24)
		cb:SetPoint('LEFT', bar, 'LEFT', x, 0)
		cb:SetChecked(beastFilter[key])
		S:HandleCheckBox(cb)
		local fs = cb.Text or _G[name .. 'Text']
		if fs then
			fs:SetText(label)
			fs:SetTextColor(1, 0.82, 0)
		else
			fs = cb:CreateFontString(nil, 'OVERLAY', 'GameFontHighlight')
			fs:SetPoint('LEFT', cb, 'RIGHT', 2, 1)
			fs:SetText(label)
			fs:SetTextColor(1, 0.82, 0)
		end
		cb:SetScript('OnClick', function(self)
			local on = self:GetChecked() and true or false
			beastFilter[key] = on
			beastFilterConf()[key] = on
			if FauxScrollFrame_SetOffset and _G.CraftListScrollFrame then
				FauxScrollFrame_SetOffset(_G.CraftListScrollFrame, 0)
				if _G.CraftListScrollFrameScrollBar then
					_G.CraftListScrollFrameScrollBar:SetValue(0)
				end
			end
			-- Stock update only — custom beastCraftUpdate caused STACK_OVERFLOW (L-46).
			if _G.CraftFrame_Update then _G.CraftFrame_Update() end
		end)
		return cb, fs
	end

	local c1, t1 = makeCheck('ElvUI_RavenCraft_BeastAvailable', 'Available', 'available', 0)
	local w1 = (t1 and t1:GetStringWidth()) or 60
	local c2, t2 = makeCheck('ElvUI_RavenCraft_BeastUnavailable', 'Unavailable', 'unavailable', 28 + w1 + 16)
	local w2 = (t2 and t2:GetStringWidth()) or 70
	makeCheck('ElvUI_RavenCraft_BeastKnown', 'Already known', 'used', 28 + w1 + 16 + 28 + w2 + 16)

	frame._ravenBeastFilters = bar
	frame._ravenBeastAvailable = c1
	frame._ravenBeastUnavailable = c2
end

-- Sticky last chat (ElvUI attributes), same as TradeSkill / AtlasLoot.
local function isChatEditOpen()
	if ChatEdit_GetActiveWindow then
		local eb = ChatEdit_GetActiveWindow()
		if eb and eb.HasFocus and eb:HasFocus() then
			return true
		end
		if eb and eb.IsShown and eb:IsShown() and eb.IsVisible and eb:IsVisible() then
			return true
		end
	end
	local df = _G.DEFAULT_CHAT_FRAME and _G.DEFAULT_CHAT_FRAME.editBox
	if df and df.HasFocus and df:HasFocus() then
		return true
	end
	if _G.ChatFrame1EditBox and _G.ChatFrame1EditBox:IsShown() and _G.ChatFrame1EditBox:IsVisible() then
		return true
	end
	if _G.ChatFrameEditBox and _G.ChatFrameEditBox:IsVisible() then
		return true
	end
	return false
end

local function getChatEditBoxForAnnounce()
	if _G.ChatEdit_ChooseBoxForSend then
		local eb = _G.ChatEdit_ChooseBoxForSend()
		if eb then return eb end
	end
	if _G.LAST_ACTIVE_CHAT_EDIT_BOX then return _G.LAST_ACTIVE_CHAT_EDIT_BOX end
	if _G.DEFAULT_CHAT_FRAME and _G.DEFAULT_CHAT_FRAME.editBox then
		return _G.DEFAULT_CHAT_FRAME.editBox
	end
	return _G.ChatFrame1EditBox or _G.ChatFrameEditBox
end

local function editBoxAttr(editBox, key)
	if not editBox then return nil end
	if editBox.GetAttribute then
		local v = editBox:GetAttribute(key)
		if v ~= nil then return v end
	end
	return editBox[key]
end

local function getAnnounceChatTarget()
	local editBox = getChatEditBoxForAnnounce()
	if not editBox then
		return 'SAY'
	end
	local channel = editBoxAttr(editBox, 'chatType') or 'SAY'
	local chatnumber
	if channel == 'WHISPER' or channel == 'BN_WHISPER' then
		chatnumber = editBoxAttr(editBox, 'tellTarget')
		if not chatnumber then return 'SAY' end
	elseif channel == 'CHANNEL' then
		chatnumber = editBoxAttr(editBox, 'channelTarget')
		if not chatnumber then return 'SAY' end
	end
	return channel, chatnumber
end

local function sendAnnounce(msg, channel, chatnumber)
	local ok = pcall(SendChatMessage, msg, channel, nil, chatnumber)
	if not ok and channel ~= 'SAY' then
		pcall(SendChatMessage, msg, 'SAY')
	end
end

local function announceCraft(craftIndex, forceChat)
	if not craftIndex or craftIndex < 1 then return false end
	local craftName, craftType = GetCraftInfo(craftIndex)
	if not craftName or craftType == 'header' then return false end

	local itemLink = GetCraftItemLink(craftIndex)
	local channel, chatnumber = getAnnounceChatTarget()

	if not itemLink then
		local enchantLink = (NORMAL_FONT_COLOR_CODE or '|cffffd200')
			.. '|Henchant:' .. tostring(craftIndex) .. '|h[' .. craftName .. ']|h|r'
		if not forceChat and isChatEditOpen() then
			if ChatEdit_InsertLink then
				ChatEdit_InsertLink('[' .. craftName .. ']')
			end
			return true
		end
		sendAnnounce('To cast ' .. enchantLink .. ' the following items are needed:', channel, chatnumber)
	else
		if not forceChat and isChatEditOpen() then
			if ChatEdit_InsertLink then
				ChatEdit_InsertLink(itemLink)
			end
			return true
		end
		sendAnnounce('To craft ' .. itemLink .. ' the following reagents are needed:', channel, chatnumber)
	end

	local chatline, itemCount = '', 0
	for i = 1, GetCraftNumReagents(craftIndex) or 0 do
		local _, _, reagentCount = GetCraftReagentInfo(craftIndex, i)
		local rlink = GetCraftReagentItemLink(craftIndex, i)
		if rlink then
			chatline = chatline .. (tonumber(reagentCount) or 1) .. 'x' .. rlink .. ' '
			itemCount = itemCount + 1
			if itemCount == 4 then
				sendAnnounce(chatline, channel, chatnumber)
				chatline, itemCount = '', 0
			end
		end
	end
	if itemCount > 0 then
		sendAnnounce(chatline, channel, chatnumber)
	end
	return true
end

local function placeAnnounceButton(frame)
	local btn = frame and frame._ravenAnnounce
	if not btn then return end
	btn:ClearAllPoints()
	-- У Craft нет Trade Goods; ставим на уровень галок / над деталями справа.
	if frame._ravenMakeable then
		local mt = frame._ravenMakeable.Text or _G['ElvUI_RavenCraft_HaveMatsText']
		if mt then
			btn:SetPoint('LEFT', mt, 'RIGHT', 16, 0)
		else
			btn:SetPoint('LEFT', frame._ravenMakeable, 'RIGHT', 110, 0)
		end
	else
		btn:SetPoint('TOPLEFT', frame, 'TOPLEFT', 520, -42)
	end
end

local function createAnnounceButton(frame)
	if frame._ravenAnnounce then return end
	local btn = CreateFrame('Button', 'ElvUI_RavenCraft_Announce', frame, 'UIPanelButtonTemplate')
	btn:SetSize(88, 22)
	btn:SetText('Announce')
	btn:SetFrameLevel((frame:GetFrameLevel() or 1) + 5)
	S:HandleButton(btn)

	btn:SetScript('OnClick', function()
		local idx = GetCraftSelectionIndex()
		if idx and idx > 0 then
			announceCraft(idx, true)
		end
	end)
	btn:SetScript('OnEnter', function(self)
		GameTooltip:SetOwner(self, 'ANCHOR_TOP')
		GameTooltip:AddLine('Announce reagents', 1, 1, 1)
		GameTooltip:AddLine('В последний канал чата (sticky).', 0.7, 0.7, 0.7)
		GameTooltip:Show()
	end)
	btn:SetScript('OnLeave', function()
		GameTooltip:Hide()
	end)

	frame._ravenAnnounce = btn
	placeAnnounceButton(frame)
end

local function hookCraftListClicks()
	for i = 1, DISPLAYED do
		local btn = _G['Craft' .. i]
		if btn and not btn._ravenShiftAnnounce3 then
			btn._ravenShiftAnnounce3 = true
			btn:RegisterForClicks('LeftButtonUp', 'RightButtonUp')
			local orig = btn:GetScript('OnClick')
			btn:SetScript('OnClick', function(self, button, down)
				local shift = IsShiftKeyDown() or (IsModifiedClick and IsModifiedClick('CHATLINK'))
				local left = (not button) or button == 'LeftButton' or button == 1
				if left and shift then
					local idx = self:GetID()
					if idx and idx > 0 then
						announceCraft(idx)
					end
					return
				end
				if orig then
					return orig(self, button, down)
				end
			end)
		end
	end
end

local filter = { makeable = false, skillup = false, search = '' }
local filtered = {}
local productIndex = {}
local origUpdate

local function conf()
	local db = E.db.ravenCraft
	if not db then
		db = { makeable = false, skillup = false }
		E.db.ravenCraft = db
	end
	return db
end

local function applyMakeable(on)
	filter.makeable = on and true or false
	conf().makeable = filter.makeable
	if CraftOnlyShowMakeable then
		pcall(CraftOnlyShowMakeable, filter.makeable)
	end
end

local function passesSkillUp(craftType)
	if not filter.skillup then return true end
	if craftType == 'header' then return true end
	return craftType ~= 'trivial'
end

local function passesSearch(name)
	local q = filter.search
	if not q or q == '' then return true end
	return strfind(strlower(name or ''), q, 1, true) ~= nil
end

local function buildFiltered()
	wipe(filtered)
	local n = GetNumCrafts() or 0
	local needClient = filter.skillup or (filter.search and filter.search ~= '')
	if not needClient then
		for i = 1, n do
			filtered[#filtered + 1] = i
		end
		return
	end
	local pendingHeader
	for i = 1, n do
		local name, craftType = GetCraftInfo(i)
		if craftType == 'header' then
			pendingHeader = i
		elseif passesSkillUp(craftType) and passesSearch(name) then
			if pendingHeader then
				filtered[#filtered + 1] = pendingHeader
				pendingHeader = nil
			end
			filtered[#filtered + 1] = i
		end
	end
end

local function ensureCraftButtons()
	local parent = _G.CraftFrame
	if not (parent and _G.Craft1 and _G.CraftListScrollFrame) then return end
	for i = 1, DISPLAYED do
		local name = 'Craft' .. i
		local btn = _G[name]
		if not btn then
			btn = CreateFrame('Button', name, parent, 'CraftButtonTemplate')
		end
		btn:ClearAllPoints()
		if i == 1 then
			btn:SetPoint('TOPLEFT', _G.CraftListScrollFrame, 'TOPLEFT', 0, -2)
		else
			btn:SetPoint('TOPLEFT', _G['Craft' .. (i - 1)], 'BOTTOMLEFT', 0, 0)
		end
		btn:SetWidth((_G.CraftListScrollFrame:GetWidth() or 300) - 18)
	end
	_G.CRAFTS_DISPLAYED = DISPLAYED
	_G.CRAFT_SKILL_HEIGHT = _G.CRAFT_SKILL_HEIGHT or ROW_HEIGHT
	hookCraftListClicks()
end

local function itemIDFromLink(link)
	if type(link) ~= 'string' then return nil end
	return tonumber(link:match('item:(%d+)'))
end

-- CraftOnlyShowMakeable → CraftFrame_Update → rebuild = C stack overflow (same as TradeSkill).
local suppressRavenCraftUpdate = false
local rebuildingCraftIndex = false

local function rebuildProductIndex()
	if rebuildingCraftIndex then return end
	rebuildingCraftIndex = true
	wipe(productIndex)
	local restore = filter.makeable and CraftOnlyShowMakeable
	if restore then
		suppressRavenCraftUpdate = true
		pcall(CraftOnlyShowMakeable, false)
	end
	for i = 1, GetNumCrafts() or 0 do
		local _, craftType = GetCraftInfo(i)
		if craftType ~= 'header' then
			local id = itemIDFromLink(GetCraftItemLink(i))
			-- Enchanting often has no created item — skip; reagent jump still by spell product if any
			if id then
				productIndex[id] = i
			end
		end
	end
	if restore then
		pcall(CraftOnlyShowMakeable, true)
		suppressRavenCraftUpdate = false
	end
	rebuildingCraftIndex = false
end

local function ravenCraftUpdate()
	if suppressRavenCraftUpdate then return end
	if not _G.CraftFrame or not _G.CraftFrame:IsShown() then return end
	ensureCraftButtons()
	if not next(productIndex) then
		rebuildProductIndex()
	end
	buildFiltered()

	local num = #filtered
	local height = _G.CRAFT_SKILL_HEIGHT or ROW_HEIGHT
	FauxScrollFrame_Update(_G.CraftListScrollFrame, num, DISPLAYED, height)

	local offset = FauxScrollFrame_GetOffset(_G.CraftListScrollFrame) or 0
	local selection = GetCraftSelectionIndex() or 0
	if _G.CraftHighlightFrame then
		_G.CraftHighlightFrame:Hide()
	end

	for i = 1, DISPLAYED do
		local btn = _G['Craft' .. i]
		local idx = filtered[i + offset]
		if btn and idx then
			local craftName, craftType, numAvailable, isExpanded = GetCraftInfo(idx)
			local color = (_G.CraftTypeColor and _G.CraftTypeColor[craftType])
				or (_G.TradeSkillTypeColor and _G.TradeSkillTypeColor[craftType])
				or { r = 1, g = 1, b = 1 }
			local text = craftName or ''
			if numAvailable and numAvailable > 0 then
				text = text .. ' [' .. numAvailable .. ']'
			end
			btn:SetID(idx)
			if btn.SetText then
				btn:SetText(text)
			end
			local fs = _G['Craft' .. i .. 'Text'] or (btn.GetFontString and btn:GetFontString())
			if fs and fs.SetTextColor then
				fs:SetTextColor(color.r, color.g, color.b)
			end
			if not btn.ravenHeaderBg then
				local bg = btn:CreateTexture(nil, 'BACKGROUND')
				bg:SetAllPoints(btn)
				bg:SetColorTexture(0.40, 0.30, 0.05, 0.55)
				btn.ravenHeaderBg = bg
			end
			if craftType == 'header' then
				btn.ravenHeaderBg:Show()
				btn:SetNormalTexture(isExpanded and E.Media.Textures.MinusButton or E.Media.Textures.PlusButton)
			else
				btn.ravenHeaderBg:Hide()
				btn:SetNormalTexture('')
			end
			if idx == selection and _G.CraftHighlightFrame then
				local hf = _G.CraftHighlightFrame
				hf:Show()
				hf:ClearAllPoints()
				hf:SetPoint('TOPLEFT', btn, 'TOPLEFT', 0, 0)
				hf:SetPoint('BOTTOMRIGHT', btn, 'BOTTOMRIGHT', 0, 0)
				if not hf.ravenSelectBg then
					local bg = hf:CreateTexture(nil, 'ARTWORK')
					bg:SetAllPoints(hf)
					bg:SetColorTexture(0.18, 0.38, 0.65, 0.28)
					hf.ravenSelectBg = bg
				end
				hf.ravenSelectBg:SetColorTexture(0.18, 0.38, 0.65, 0.28)
				hf.ravenSelectBg:Show()
				local hl = _G.CraftHighlight
				if hl then
					hl:SetTexture(E.Media.Textures.Highlight)
					hl:SetVertexColor(0.40, 0.60, 0.90)
					hl:SetAlpha(0.35)
					hl:SetAllPoints(hf)
				end
			end
			btn:Show()
		elseif btn then
			btn:Hide()
		end
	end

	local collapse = _G.CraftCollapseAllButton
	if collapse then
		if collapse.collapsed then
			collapse:SetNormalTexture(E.Media.Textures.PlusButton)
		else
			collapse:SetNormalTexture(E.Media.Textures.MinusButton)
		end
	end
end

local function refreshList()
	if _G.CraftFrame and _G.CraftFrame:IsShown() then
		FauxScrollFrame_SetOffset(_G.CraftListScrollFrame, 0)
		if _G.CraftListScrollFrameScrollBar then
			_G.CraftListScrollFrameScrollBar:SetValue(0)
		end
		ravenCraftUpdate()
	end
end

local function findCraftByItemID(itemID)
	if not itemID then return nil end
	if not next(productIndex) then
		rebuildProductIndex()
	end
	return productIndex[itemID]
end

local function jumpToCraft(index)
	if not index then return end
	if filter.makeable then
		applyMakeable(false)
		local frame = _G.CraftFrame
		if frame and frame._ravenMakeable then
			frame._ravenMakeable:SetChecked(false)
		end
	end
	SelectCraft(index)
	if _G.CraftFrame_SetSelection then
		_G.CraftFrame_SetSelection(index)
	end
	buildFiltered()
	local pos
	for i, idx in ipairs(filtered) do
		if idx == index then
			pos = i
			break
		end
	end
	local list = _G.CraftListScrollFrame
	if pos and list then
		local maxOff = math_max(0, #filtered - DISPLAYED)
		local offset = math_min(maxOff, math_max(0, pos - 1))
		FauxScrollFrame_SetOffset(list, offset)
		if _G.CraftListScrollFrameScrollBar then
			_G.CraftListScrollFrameScrollBar:SetValue(offset * (_G.CRAFT_SKILL_HEIGHT or ROW_HEIGHT))
		end
	end
	ravenCraftUpdate()
end

local function hookCraftReagents()
	local maxR = _G.MAX_CRAFT_REAGENTS or 8
	for i = 1, maxR do
		local btn = _G['CraftReagent' .. i]
		if btn and not btn._ravenReagentJump then
			btn._ravenReagentJump = true
			btn:RegisterForClicks('LeftButtonUp', 'RightButtonUp')
			btn:HookScript('OnClick', function(self, button)
				if button ~= 'RightButton' then return end
				local sel = GetCraftSelectionIndex and GetCraftSelectionIndex()
				if not sel or sel < 1 then return end
				local ri = self:GetID() or i
				local craft = findCraftByItemID(itemIDFromLink(GetCraftReagentItemLink(sel, ri)))
				if craft then
					jumpToCraft(craft)
				end
			end)
			btn:HookScript('OnEnter', function(self)
				local sel = GetCraftSelectionIndex and GetCraftSelectionIndex()
				if not sel or sel < 1 or not GameTooltip then return end
				local ri = self:GetID() or i
				if findCraftByItemID(itemIDFromLink(GetCraftReagentItemLink(sel, ri))) then
					GameTooltip:AddLine(' ')
					GameTooltip:AddLine('ПКМ: открыть рецепт', 0.4, 0.8, 1)
					GameTooltip:Show()
				end
			end)
		end
	end
end

local function createFilters(frame)
	if frame._ravenCraftFilters then return end
	frame._ravenCraftFilters = true
	local db = conf()
	filter.makeable = db.makeable and true or false
	filter.skillup = db.skillup and true or false

	local skillup = CreateFrame('CheckButton', 'ElvUI_RavenCraft_SkillUp', frame, 'UICheckButtonTemplate')
	skillup:Size(24, 24)
	skillup:SetPoint('TOPLEFT', frame, 'TOPLEFT', 360, -42)
	skillup:SetChecked(filter.skillup)
	S:HandleCheckBox(skillup)
	local skillupText = skillup.Text or _G[skillup:GetName() .. 'Text']
	if skillupText then
		skillupText:SetText('Improves skill')
		skillupText:SetTextColor(1, 0.82, 0)
	else
		skillupText = skillup:CreateFontString(nil, 'OVERLAY', 'GameFontHighlight')
		skillupText:SetPoint('LEFT', skillup, 'RIGHT', 2, 1)
		skillupText:SetText('Improves skill')
		skillupText:SetTextColor(1, 0.82, 0)
	end
	skillup:SetScript('OnClick', function(self)
		filter.skillup = self:GetChecked() and true or false
		conf().skillup = filter.skillup
		refreshList()
	end)

	local makeable = CreateFrame('CheckButton', 'ElvUI_RavenCraft_HaveMats', frame, 'UICheckButtonTemplate')
	makeable:Size(24, 24)
	makeable:SetPoint('LEFT', skillupText or skillup, 'RIGHT', 16, 0)
	makeable:SetChecked(filter.makeable)
	S:HandleCheckBox(makeable)
	local makeableText = makeable.Text or _G[makeable:GetName() .. 'Text']
	if makeableText then
		makeableText:SetText('Have materials')
		makeableText:SetTextColor(1, 0.82, 0)
	else
		local fs = makeable:CreateFontString(nil, 'OVERLAY', 'GameFontHighlight')
		fs:SetPoint('LEFT', makeable, 'RIGHT', 2, 1)
		fs:SetText('Have materials')
		fs:SetTextColor(1, 0.82, 0)
	end
	makeable:SetScript('OnClick', function(self)
		applyMakeable(self:GetChecked())
		wipe(productIndex)
		rebuildProductIndex()
		refreshList()
	end)

	local search = CreateFrame('EditBox', 'ElvUI_RavenCraft_Search', frame, 'InputBoxTemplate')
	search:SetAutoFocus(false)
	search:Size(220, 20)
	search:SetPoint('BOTTOMLEFT', frame, 'BOTTOMLEFT', 20, 16)
	S:HandleEditBox(search)
	local placeholder = search:CreateFontString(nil, 'OVERLAY', 'GameFontDisable')
	placeholder:SetPoint('LEFT', search, 'LEFT', 8, 0)
	placeholder:SetText('Search')
	search._ravenPH = placeholder
	search:SetScript('OnTextChanged', function(self)
		local t = self:GetText() or ''
		filter.search = strlower(t)
		if self._ravenPH then
			self._ravenPH:SetShown(t == '')
		end
		refreshList()
	end)
	search:SetScript('OnEscapePressed', function(self)
		self:SetText('')
		self:ClearFocus()
		filter.search = ''
		refreshList()
	end)

	frame._ravenSkillUp = skillup
	frame._ravenMakeable = makeable
	frame._ravenSearch = search
end

local function layoutWide(frame)
	frame:SetSize(720, 480)
	if frame.backdrop then
		frame.backdrop:ClearAllPoints()
		frame.backdrop:SetAllPoints()
	end

	local list = _G.CraftListScrollFrame
	local detail = _G.CraftDetailScrollFrame
	local rank = _G.CraftRankFrame

	if rank then
		rank:ClearAllPoints()
		rank:SetPoint('TOPLEFT', frame, 'TOPLEFT', 24, -48)
		rank:Size(320, 16)
	end
	if _G.CraftExpandButtonFrame then
		_G.CraftExpandButtonFrame:ClearAllPoints()
		_G.CraftExpandButtonFrame:SetPoint('TOPLEFT', frame, 'TOPLEFT', 16, -72)
	end

	if list then
		list:ClearAllPoints()
		list:SetPoint('TOPLEFT', frame, 'TOPLEFT', 34, -110)
		list:SetPoint('BOTTOMLEFT', frame, 'BOTTOMLEFT', 34, 48)
		list:SetWidth(320)
	end
	local listSB = _G.CraftListScrollFrameScrollBar
	if listSB and list then
		listSB:ClearAllPoints()
		listSB:SetPoint('TOPRIGHT', list, 'TOPLEFT', -4, -18)
		listSB:SetPoint('BOTTOMRIGHT', list, 'BOTTOMLEFT', -4, 18)
	end
	if detail then
		detail:ClearAllPoints()
		detail:SetPoint('TOPLEFT', list, 'TOPRIGHT', 20, 0)
		detail:SetPoint('BOTTOMRIGHT', frame, 'BOTTOMRIGHT', -36, 48)
	end

	-- Stock y=86 sits inside the tall 18-row list; park under the list (scrollbar bottom).
	local ptsText = _G.CraftFramePointsText
	if ptsText and list then
		ptsText:ClearAllPoints()
		ptsText:SetPoint('TOPLEFT', list, 'BOTTOMLEFT', 80, -6)
	end

	if _G.CraftCancelButton then
		_G.CraftCancelButton:ClearAllPoints()
		_G.CraftCancelButton:SetPoint('BOTTOMRIGHT', frame, 'BOTTOMRIGHT', -20, 16)
	end
	if _G.CraftCreateButton and _G.CraftCancelButton then
		_G.CraftCreateButton:ClearAllPoints()
		_G.CraftCreateButton:SetPoint('RIGHT', _G.CraftCancelButton, 'LEFT', -8, 0)
	end

	if frame._ravenSkillUp and rank then
		frame._ravenSkillUp:ClearAllPoints()
		frame._ravenSkillUp:SetPoint('LEFT', rank, 'RIGHT', 28, 0)
	end
	if frame._ravenMakeable and frame._ravenSkillUp then
		local st = frame._ravenSkillUp.Text or _G['ElvUI_RavenCraft_SkillUpText']
		frame._ravenMakeable:ClearAllPoints()
		if st then
			frame._ravenMakeable:SetPoint('LEFT', st, 'RIGHT', 16, 0)
		else
			frame._ravenMakeable:SetPoint('LEFT', frame._ravenSkillUp, 'RIGHT', 110, 0)
		end
	end

	placeAnnounceButton(frame)
end

function S:SkinCraft()
	if not (E.private.skins.blizzard.enable and E.private.skins.blizzard.craft) then return end

	local CraftFrame = _G.CraftFrame
	S:HandleFrame(CraftFrame, true, nil, 11, -12, -32, 76)

	local CraftRankFrame = _G.CraftRankFrame
	CraftRankFrame:StripTextures()
	CraftRankFrame:CreateBackdrop()
	CraftRankFrame:SetStatusBarTexture(E.media.normTex)
	CraftRankFrame:SetStatusBarColor(0.13, 0.35, 0.80)
	E:RegisterStatusBar(CraftRankFrame)
	_G.CraftRankFrameBorder:StripTextures()

	_G.CraftListScrollFrame:StripTextures()
	_G.CraftDetailScrollFrame:StripTextures()
	_G.CraftDetailScrollChildFrame:StripTextures()
	S:HandleScrollBar(_G.CraftListScrollFrameScrollBar)
	S:HandleScrollBar(_G.CraftDetailScrollFrameScrollBar)

	S:HandleButton(_G.CraftCancelButton)
	S:HandleButton(_G.CraftCreateButton)
	S:HandleCloseButton(_G.CraftFrameCloseButton, CraftFrame.backdrop)

	_G.CraftExpandButtonFrame:StripTextures()
	local CraftCollapseAllButton = _G.CraftCollapseAllButton
	if CraftCollapseAllButton then
		CraftCollapseAllButton:GetNormalTexture():Point('LEFT', 3, 2)
		CraftCollapseAllButton:GetNormalTexture():Size(15)
		CraftCollapseAllButton:SetHighlightTexture(E.ClearTexture)
		CraftCollapseAllButton.SetHighlightTexture = E.noop
		CraftCollapseAllButton:SetDisabledTexture(E.Media.Textures.MinusButton)
		CraftCollapseAllButton.SetDisabledTexture = E.noop
	end

	_G.CraftRequirements:SetTextColor(1, 0.80, 0.10)

	for i = 1, _G.MAX_CRAFT_REAGENTS do
		local icon = _G['CraftReagent' .. i .. 'IconTexture']
		local count = _G['CraftReagent' .. i .. 'Count']
		local nameFrame = _G['CraftReagent' .. i .. 'NameFrame']
		S:HandleIcon(icon, true)
		icon:SetDrawLayer('ARTWORK')
		count:SetDrawLayer('OVERLAY')
		nameFrame:SetAlpha(0)
	end

	layoutWide(CraftFrame)
	createFilters(CraftFrame)
	createBeastFilters(CraftFrame)
	createAnnounceButton(CraftFrame)
	ensureCraftButtons()

	origUpdate = _G.CraftFrame_Update
	_G.CraftFrame_Update = function(...)
		if suppressRavenCraftUpdate then return end
		if not CraftFrame:IsShown() then
			if origUpdate then origUpdate(...) end
			return
		end
		-- Beast Training: stock Update only (custom beastCraftUpdate → STACK_OVERFLOW, L-46).
		-- CRAFTS_DISPLAYED=18 + Craft9–18 buttons — same as professions.
		if isBeastTrainingCraftUI() then
			setRavenCraftExtras(false)
			ensureCraftButtons()
			if origUpdate then origUpdate(...) end
			return
		end
		setRavenCraftExtras(true)
		ravenCraftUpdate()
	end

	CraftFrame:HookScript('OnShow', function()
		layoutWide(CraftFrame)
		ensureCraftButtons()
		if isBeastTrainingCraftUI() then
			setRavenCraftExtras(false)
			ensureCraftButtons()
			if filter.makeable and CraftOnlyShowMakeable then
				-- Have Mats на Beast Training не нужен и на Raven может подвесить клиент.
				suppressRavenCraftUpdate = true
				pcall(CraftOnlyShowMakeable, false)
				suppressRavenCraftUpdate = false
				filter.makeable = false
				if CraftFrame._ravenMakeable then CraftFrame._ravenMakeable:SetChecked(false) end
			end
			if origUpdate then origUpdate() end
			return
		end
		setRavenCraftExtras(true)
		suppressRavenCraftUpdate = true
		applyMakeable(filter.makeable)
		suppressRavenCraftUpdate = false
		wipe(productIndex)
		-- Индекс продуктов тяжелый (GetItemInfo на все рецепты) — не блокируем OnShow.
		local function finishOpen()
			if not (CraftFrame:IsShown() and not isBeastTrainingCraftUI()) then return end
			rebuildProductIndex()
			refreshList()
		end
		if _G.C_Timer and _G.C_Timer.After then
			_G.C_Timer.After(0, finishOpen)
		else
			finishOpen()
		end
	end)

	local CraftIcon = _G.CraftIcon
	CraftIcon:CreateBackdrop()

	hooksecurefunc('CraftFrame_SetSelection', function(id)
		if not id then return end
		local CraftReagentLabel = _G.CraftReagentLabel
		if CraftReagentLabel and _G.CraftDescription then
			CraftReagentLabel:Point('TOPLEFT', _G.CraftDescription, 'BOTTOMLEFT', 0, -10)
		end
		if CraftIcon:GetNormalTexture() then
			S:HandleIcon(CraftIcon:GetNormalTexture())
		end
		CraftIcon:Size(40)
		CraftIcon:Point('TOPLEFT', 2, -3)

		local skillLink = GetCraftItemLink(id)
		if skillLink then
			local _, _, quality = GetItemInfo(skillLink)
			if quality and quality > 1 then
				local r, g, b = GetItemQualityColor(quality)
				CraftIcon.backdrop:SetBackdropBorderColor(r, g, b)
				_G.CraftName:SetTextColor(r, g, b)
			else
				CraftIcon.backdrop:SetBackdropBorderColor(unpack(E.media.bordercolor))
				_G.CraftName:SetTextColor(1, 1, 1)
			end
		end

		local numReagents = GetCraftNumReagents(id)
		for i = 1, numReagents do
			local _, _, reagentCount, playerReagentCount = GetCraftReagentInfo(id, i)
			local reagentLink = GetCraftReagentItemLink(id, i)
			local icon = _G['CraftReagent' .. i .. 'IconTexture']
			local name = _G['CraftReagent' .. i .. 'Name']
			local jumpable = reagentLink and findCraftByItemID(itemIDFromLink(reagentLink))
			if reagentLink then
				local _, _, quality = GetItemInfo(reagentLink)
				if quality and quality > 1 then
					local r, g, b = GetItemQualityColor(quality)
					if playerReagentCount < reagentCount then
						name:SetTextColor(0.5, 0.5, 0.5)
					else
						name:SetTextColor(r, g, b)
					end
					icon.backdrop:SetBackdropBorderColor(r, g, b)
				else
					icon.backdrop:SetBackdropBorderColor(unpack(E.media.bordercolor))
				end
			end
			if jumpable and name then
				name:SetTextColor(0.4, 0.85, 1)
			end
		end
	end)

	hookCraftReagents()
	applyMakeable(filter.makeable)
end

S:AddCallbackForAddon('Blizzard_CraftUI', 'SkinCraft')
