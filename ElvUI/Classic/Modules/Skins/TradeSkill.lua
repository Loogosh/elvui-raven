local E, L, V, P, G = unpack(ElvUI)
local S = E:GetModule('Skins')

local _G = _G
local strfind = strfind
local strlower = strlower
local unpack, select = unpack, select
local ipairs = ipairs
local wipe = wipe
local CreateFrame = CreateFrame
local GetItemInfo = GetItemInfo
local GetNumTradeSkills = GetNumTradeSkills
local GetTradeSkillNumReagents = GetTradeSkillNumReagents
local GetTradeSkillInfo = GetTradeSkillInfo
local GetItemQualityColor = GetItemQualityColor
local GetTradeSkillItemLink = GetTradeSkillItemLink
local GetTradeSkillReagentInfo = GetTradeSkillReagentInfo
local GetTradeSkillReagentItemLink = GetTradeSkillReagentItemLink
local GetTradeSkillSelectionIndex = GetTradeSkillSelectionIndex
local TradeSkillOnlyShowMakeable = TradeSkillOnlyShowMakeable
local hooksecurefunc = hooksecurefunc
local pcall = pcall
local SelectTradeSkill = SelectTradeSkill
local FauxScrollFrame_Update = FauxScrollFrame_Update
local FauxScrollFrame_GetOffset = FauxScrollFrame_GetOffset
local FauxScrollFrame_SetOffset = FauxScrollFrame_SetOffset
local GameTooltip = GameTooltip
local math_max = math.max
local math_min = math.min
local math_floor = math.floor
local SendChatMessage = SendChatMessage
local IsShiftKeyDown = IsShiftKeyDown
local GetTradeSkillNumMade = GetTradeSkillNumMade
local GetTradeSkillRecipeLink = GetTradeSkillRecipeLink
local ChatEdit_InsertLink = ChatEdit_InsertLink
local ChatEdit_GetActiveWindow = ChatEdit_GetActiveWindow
local GetNumSkillLines = GetNumSkillLines
local GetSkillLineInfo = GetSkillLineInfo
local GetSpellInfo = GetSpellInfo
local InCombatLockdown = InCombatLockdown
local GetTradeSkillLine = GetTradeSkillLine

-- Больше строк списка, чем стоковые 8.
local DISPLAYED = 18
local ROW_HEIGHT = 16

-- Skill line name → spell that opens the TradeSkill UI (Raven: CastSpellByName no-op).
local PROF_OPEN_SPELL = {
	Mining = 'Smelting',
}
-- Secondary skills that are not TradeSkill windows.
local PROF_NAV_SKIP = {
	Riding = true,
	Fishing = true,
}

-- AtlasLoot / Turtle: Shift+Click по рецепту при закрытом чате → анонс реагентов
-- в последний sticky-канал (ElvUI: ChatFrame1EditBox:GetAttribute('chatType')).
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

-- forceChat: кнопка Announce всегда шлёт в sticky-канал (не InsertLink).
local function announceTradeSkill(skillIndex, forceChat)
	if not skillIndex or skillIndex < 1 then return false end
	local skillName, skillType = GetTradeSkillInfo(skillIndex)
	if not skillName or skillType == 'header' then return false end

	local itemLink = GetTradeSkillItemLink(skillIndex)
	local recipeLink = GetTradeSkillRecipeLink and GetTradeSkillRecipeLink(skillIndex)
	local link = itemLink or recipeLink
	if not link then
		link = '[' .. skillName .. ']'
	end

	local minMade = GetTradeSkillNumMade and select(1, GetTradeSkillNumMade(skillIndex))
	local craftnumber = ''
	if minMade and minMade > 1 then
		craftnumber = tostring(minMade) .. 'x'
	end

	if not forceChat and isChatEditOpen() then
		if ChatEdit_InsertLink then
			ChatEdit_InsertLink(recipeLink or itemLink or link)
		end
		return true
	end

	local channel, chatnumber = getAnnounceChatTarget()
	sendAnnounce('To craft ' .. craftnumber .. link .. ' the following reagents are needed:', channel, chatnumber)

	local chatline, itemCount = '', 0
	local numReagents = GetTradeSkillNumReagents(skillIndex) or 0
	for i = 1, numReagents do
		local _, _, reagentCount = GetTradeSkillReagentInfo(skillIndex, i)
		local rlink = GetTradeSkillReagentItemLink(skillIndex, i)
		if rlink then
			local qty = tonumber(reagentCount) or 1
			chatline = chatline .. qty .. 'x' .. rlink .. ' '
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

-- Высота как у Trade Goods / All Slots; X — над иконкой крафта.
local function placeAnnounceButton(frame)
	local btn = frame and frame._ravenAnnounce
	if not btn then return end
	btn:ClearAllPoints()
	local inv = _G.TradeSkillInvSlotDropDown or _G.TradeSkillSubClassDropDown
	local icon = _G.TradeSkillSkillIcon
	if inv and icon then
		btn:SetPoint('TOP', inv, 'TOP', 0, 0)
		btn:SetPoint('LEFT', icon, 'LEFT', 0, 0)
	elseif icon then
		btn:SetPoint('BOTTOMLEFT', icon, 'TOPLEFT', 0, 8)
	else
		btn:SetPoint('TOPLEFT', frame, 'TOPLEFT', 380, -96)
	end
	local fav = frame._ravenFavorite
	if fav then
		fav:SetParent(frame)
		fav:ClearAllPoints()
		-- Right side of TradeSkill chrome (previous place; not next to Announce).
		fav:SetPoint('TOP', btn, 'TOP', 0, 0)
		fav:SetPoint('RIGHT', frame, 'RIGHT', -48, 0)
		fav:Show()
	end
end

local function createAnnounceButton(frame)
	if frame._ravenAnnounce then return end
	local btn = CreateFrame('Button', 'ElvUI_RavenTS_Announce', frame, 'UIPanelButtonTemplate')
	btn:SetSize(88, 22)
	btn:SetText('Announce')
	btn:SetFrameLevel((frame:GetFrameLevel() or 1) + 5)
	S:HandleButton(btn)

	btn:SetScript('OnClick', function()
		local idx = GetTradeSkillSelectionIndex()
		if idx and idx > 0 then
			announceTradeSkill(idx, true)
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

-- Forward locals MUST sit above bindFavoriteScripts (Lua lexical scope).
-- Otherwise OnMouseUp reads a nil global and the real toggle never runs.
local refreshFavoriteButton
local toggleFavoriteSelected

local function stripFavoriteChrome(btn)
	if not btn then return end
	if btn.backdrop then
		btn.backdrop:Hide()
		btn.backdrop = nil
	end
	if btn.SetBackdrop then
		btn:SetBackdrop(nil)
	end
end

-- Hit area: this client alpha-tests button textures — hollow star / alpha≈0 = no click.
-- Use a solid full-rect NormalTexture (near-invisible) so the whole 32×32 receives mouse.
local function ensureFavoriteHitArea(btn)
	if not btn then return end
	btn:EnableMouse(true)
	btn:RegisterForClicks('LeftButtonUp')
	btn:SetSize(32, 32)
	if btn.SetHitRectInsets then
		btn:SetHitRectInsets(0, 0, 0, 0)
	end
	btn:SetNormalTexture([[Interface\Buttons\WHITE8X8]])
	local hit = btn:GetNormalTexture()
	if hit then
		hit:SetAllPoints(btn)
		if hit.SetColorTexture then
			hit:SetColorTexture(1, 1, 1, 0.12)
		else
			hit:SetVertexColor(1, 1, 1, 0.12)
		end
		hit:SetDrawLayer('BACKGROUND')
	end
	btn:SetPushedTexture([[Interface\Buttons\WHITE8X8]])
	local pushed = btn:GetPushedTexture()
	if pushed then
		pushed:SetAllPoints(btn)
		if pushed.SetColorTexture then
			pushed:SetColorTexture(1, 0.82, 0, 0.2)
		else
			pushed:SetVertexColor(1, 0.82, 0, 0.2)
		end
		pushed:SetDrawLayer('BACKGROUND')
	end
	btn:SetHighlightTexture([[Interface\Buttons\WHITE8X8]])
	local hl = btn:GetHighlightTexture()
	if hl then
		hl:SetAllPoints(btn)
		if hl.SetColorTexture then
			hl:SetColorTexture(1, 0.82, 0, 0.25)
		else
			hl:SetVertexColor(1, 0.82, 0, 0.25)
		end
	end
end

-- Two custom TGA models (stock ReputationStar empty half is black — not yellowable):
--   FavoriteStarOutline.tga = yellow contour (not favorited)
--   FavoriteStarFilled.tga  = solid yellow star (favorited)
local FAV_TEX_OUTLINE = [[Interface\AddOns\ElvUI\Core\Media\Textures\FavoriteStarOutline]]
local FAV_TEX_FILLED = [[Interface\AddOns\ElvUI\Core\Media\Textures\FavoriteStarFilled]]

local function ensureFavoriteIcon(btn)
	local icon = btn.Icon
	if not icon then
		icon = btn:CreateTexture(nil, 'ARTWORK')
		icon:SetPoint('CENTER')
		icon:SetSize(22, 22)
		btn.Icon = icon
	end
	-- Above button NormalTexture (hit plate); otherwise filled/outline swap is invisible.
	icon:SetDrawLayer('OVERLAY', 7)
	icon:SetTexCoord(0, 1, 0, 1)
	icon:SetVertexColor(1, 1, 1)
	icon:SetDesaturated(false)
	icon:SetAlpha(1)
	icon:Show()
	if btn.Star then
		btn.Star:Hide()
	end
	return icon
end

local function bindFavoriteScripts(frame, btn)
	btn:RegisterForClicks('LeftButtonUp')
	btn:SetScript('OnMouseUp', nil)
	btn:SetScript('OnClick', function()
		toggleFavoriteSelected()
	end)
	btn:SetScript('OnEnter', function(self)
		if self.Icon then
			self.Icon:SetVertexColor(1, 1, 0.85)
		end
		GameTooltip:SetOwner(self, 'ANCHOR_TOP')
		GameTooltip:AddLine('Favorites', 1, 1, 1)
		GameTooltip:AddLine('Add or remove the selected recipe.', 0.7, 0.7, 0.7, true)
		GameTooltip:Show()
	end)
	btn:SetScript('OnLeave', function()
		GameTooltip:Hide()
		refreshFavoriteButton(frame)
	end)
end

local function createFavoriteButton(frame)
	local btn = frame._ravenFavorite or _G.ElvUI_RavenTS_Favorite
	if btn then
		btn:SetParent(frame)
		stripFavoriteChrome(btn)
		ensureFavoriteHitArea(btn)
		ensureFavoriteIcon(btn)
		bindFavoriteScripts(frame, btn)
		frame._ravenFavorite = btn
		placeAnnounceButton(frame)
		if refreshFavoriteButton then refreshFavoriteButton(frame) end
		return
	end
	btn = CreateFrame('Button', 'ElvUI_RavenTS_Favorite', frame)
	btn:SetFrameLevel((frame:GetFrameLevel() or 1) + 50)
	stripFavoriteChrome(btn)
	ensureFavoriteHitArea(btn)
	local icon = ensureFavoriteIcon(btn)
	icon:SetTexture(FAV_TEX_OUTLINE)

	bindFavoriteScripts(frame, btn)
	frame._ravenFavorite = btn
	placeAnnounceButton(frame)
	if refreshFavoriteButton then refreshFavoriteButton(frame) end
end

local function hookTradeSkillListClicks()
	for i = 1, DISPLAYED do
		local btn = _G['TradeSkillSkill' .. i]
		-- Переустановка обёртки: sticky-канал + LeftButton без аргумента на Raven.
		if btn and not btn._ravenShiftAnnounce4 then
			btn._ravenShiftAnnounce4 = true
			btn:RegisterForClicks('LeftButtonUp', 'RightButtonUp')
			local orig = btn:GetScript('OnClick')
			-- Prefer stock/original under prior raven wrappers.
			if btn._ravenOrigListClick then
				orig = btn._ravenOrigListClick
			else
				btn._ravenOrigListClick = orig
			end
			btn:SetScript('OnClick', function(self, button, down)
				if self._ravenFavHeader then
					local db = conf()
					db.favExpanded = not db.favExpanded
					if _G.TradeSkillFrame_Update then
						_G.TradeSkillFrame_Update()
					end
					return
				end
				local shift = IsShiftKeyDown() or (IsModifiedClick and IsModifiedClick('CHATLINK'))
				local left = (not button) or button == 'LeftButton' or button == 1
				if left and shift then
					local idx = self:GetID()
					if idx and idx > 0 then
						announceTradeSkill(idx)
					end
					-- Не отдаём стоку: иначе ChatEdit_InsertLink в никуда.
					return
				end
				if orig then
					return orig(self, button, down)
				end
			end)
		end
	end
end

local filter = {
	makeable = false,
	skillup = false,
	search = '',
}
local filtered = {} -- skillIndex list after filters; may include FAV_HEADER sentinel
local FAV_HEADER = -1 -- synthetic Favorites section (not a TradeSkill index)
local origUpdate
-- refreshFavoriteButton / toggleFavoriteSelected: forward-declared above bindFavoriteScripts

local function conf()
	local db = E.db.ravenTradeSkill
	if not db then
		db = { makeable = false, skillup = false }
		E.db.ravenTradeSkill = db
	end
	if type(db.favorites) ~= 'table' then
		db.favorites = {}
	end
	if db.favExpanded == nil then
		db.favExpanded = true
	end
	return db
end

local function applyMakeable(on)
	filter.makeable = on and true or false
	conf().makeable = filter.makeable
	if TradeSkillOnlyShowMakeable then
		pcall(TradeSkillOnlyShowMakeable, filter.makeable)
	end
end

-- Improves skill: всё кроме gray (trivial). Headers всегда.
local function passesSkillUp(skillType)
	if not filter.skillup then return true end
	if skillType == 'header' then return true end
	return skillType ~= 'trivial'
end

local function passesSearch(name, skillType)
	local q = filter.search
	if not q or q == '' then return true end
	if skillType == 'header' then return true end -- header visibility fixed in buildFiltered
	return strfind(strlower(name or ''), q, 1, true) ~= nil
end

-- Raven Survival (and some custom crafts) leave holes: GetTradeSkillInfo(i) → nil,nil
-- while GetNumTradeSkills() still counts them. Drawing those indices = empty artifact rows.
local function skillRowValid(i)
	local name, skillType = GetTradeSkillInfo(i)
	if type(name) ~= 'string' or name == '' then return false end
	if type(skillType) ~= 'string' or skillType == '' then return false end
	return true, name, skillType
end

-- Higher skill demand first (orange→grey), then A→Z. No numeric "Requires N" on this API.
local DIFF_RANK = {
	difficult = 1,
	optimal = 2,
	medium = 3,
	easy = 4,
	trivial = 5,
}

local function compareSkillIndices(a, b)
	local nameA, typeA = GetTradeSkillInfo(a)
	local nameB, typeB = GetTradeSkillInfo(b)
	local rankA = DIFF_RANK[typeA] or 50
	local rankB = DIFF_RANK[typeB] or 50
	if rankA ~= rankB then
		return rankA < rankB
	end
	local lowA = strlower(nameA or '')
	local lowB = strlower(nameB or '')
	if lowA ~= lowB then
		return lowA < lowB
	end
	return a < b
end

local function sortSkillIndices(list)
	if type(list) ~= 'table' or #list < 2 then return end
	table.sort(list, compareSkillIndices)
end

-- Keep header order; sort recipes under each header (and any leading orphans).
local function sortWithinCategories(indices)
	local out = {}
	local i = 1
	local n = #indices
	while i <= n do
		local idx = indices[i]
		local ok, _, skillType = skillRowValid(idx)
		if ok and skillType == 'header' then
			out[#out + 1] = idx
			i = i + 1
			local batch = {}
			while i <= n do
				local j = indices[i]
				local ok2, _, st2 = skillRowValid(j)
				if ok2 and st2 == 'header' then
					break
				end
				if ok2 then
					batch[#batch + 1] = j
				end
				i = i + 1
			end
			sortSkillIndices(batch)
			for b = 1, #batch do
				out[#out + 1] = batch[b]
			end
		else
			local batch = {}
			while i <= n do
				local j = indices[i]
				local ok2, _, st2 = skillRowValid(j)
				if ok2 and st2 == 'header' then
					break
				end
				if ok2 then
					batch[#batch + 1] = j
				end
				i = i + 1
			end
			sortSkillIndices(batch)
			for b = 1, #batch do
				out[#out + 1] = batch[b]
			end
		end
	end
	return out
end

local function buildFiltered()
	wipe(filtered)
	local n = GetNumTradeSkills() or 0
	local base = {}
	local needClient = (filter.skillup or (filter.search and filter.search ~= ''))
	if not needClient then
		for i = 1, n do
			if skillRowValid(i) then
				base[#base + 1] = i
			end
		end
	else
		local pendingHeader
		for i = 1, n do
			local ok, name, skillType = skillRowValid(i)
			if ok then
				if skillType == 'header' then
					pendingHeader = i
				else
					if passesSkillUp(skillType) and passesSearch(name, skillType) then
						if pendingHeader then
							base[#base + 1] = pendingHeader
							pendingHeader = nil
						end
						base[#base + 1] = i
					end
				end
			end
		end
	end
	base = sortWithinCategories(base)

	-- Favorites block first (duplicates still appear in normal categories below).
	local line = GetTradeSkillLine and GetTradeSkillLine()
	if (not line or line == '' or line == 'UNKNOWN') and _G.TradeSkillFrameTitleText then
		line = _G.TradeSkillFrameTitleText:GetText()
	end
	local favSet = line and conf().favorites and conf().favorites[line]
	local favRows = {}
	if type(favSet) == 'table' and next(favSet) then
		for i = 1, n do
			local ok, name, skillType = skillRowValid(i)
			if ok and skillType ~= 'header' and passesSkillUp(skillType) and passesSearch(name, skillType) then
				local link = GetTradeSkillItemLink(i)
				local id = type(link) == 'string' and tonumber(link:match('item:(%d+)'))
				if id and favSet[id] then
					favRows[#favRows + 1] = i
				end
			end
		end
	end
	sortSkillIndices(favRows)
	if #favRows > 0 then
		filtered[#filtered + 1] = FAV_HEADER
		if conf().favExpanded ~= false then
			for _, idx in ipairs(favRows) do
				filtered[#filtered + 1] = idx
			end
		end
	end
	for _, idx in ipairs(base) do
		filtered[#filtered + 1] = idx
	end
end

local function ensureSkillButtons()
	local parent = _G.TradeSkillFrame
	if not (parent and _G.TradeSkillSkill1 and _G.TradeSkillListScrollFrame) then return end

	for i = 1, DISPLAYED do
		local name = 'TradeSkillSkill' .. i
		local btn = _G[name]
		if not btn then
			btn = CreateFrame('Button', name, parent, 'TradeSkillSkillButtonTemplate')
		end
		btn:ClearAllPoints()
		if i == 1 then
			btn:SetPoint('TOPLEFT', _G.TradeSkillListScrollFrame, 'TOPLEFT', 0, -2)
		else
			btn:SetPoint('TOPLEFT', _G['TradeSkillSkill' .. (i - 1)], 'BOTTOMLEFT', 0, 0)
		end
		btn:SetWidth((_G.TradeSkillListScrollFrame:GetWidth() or 300) - 18)
	end
	_G.TRADE_SKILLS_DISPLAYED = DISPLAYED
	_G.TRADE_SKILL_HEIGHT = _G.TRADE_SKILL_HEIGHT or ROW_HEIGHT
	hookTradeSkillListClicks()
end

local function itemIDFromLink(link)
	if type(link) ~= 'string' then return nil end
	return tonumber(link:match('item:(%d+)'))
end

-- itemID → skillIndex (полный список, без makeable-фильтра).
local productIndex = {}
-- itemID → profession open-spell name (session cache across TradeSkill windows).
local craftByItem = {}
-- Seed: common Engineering mats used by Survival / other crafts (Raven/Turtle).
do
	local eng = 'Engineering'
	for _, id in ipairs({
		4359, -- Handful of Copper Bolts
		4361, -- Copper Tube
		4404, -- Silver Contact
		4371, -- Bronze Tube
		4382, -- Bronze Framework
		4387, -- Iron Strut
		4389, -- Gyrochronatom
		10558, -- Gold Power Core
		10559, -- Mithril Tube
		10561, -- Mithril Casing
		15994, -- Thorium Widget
		16006, -- Delicate Arcanite Converter
	}) do
		craftByItem[id] = eng
	end
end
-- TradeSkillOnlyShowMakeable → TradeSkillFrame_Update → снова rebuild = C stack overflow (RavenDiag FREEZE ~39s).
local suppressRavenUpdate = false
local rebuildingIndex = false
local pendingJumpItemID = nil
local reagentOpener -- SecureActionButton overlay for cross-profession open

local function currentTradeSkillLine()
	if GetTradeSkillLine then
		local name = GetTradeSkillLine()
		if type(name) == 'string' and name ~= '' and name ~= 'UNKNOWN' then
			return name
		end
	end
	local title = _G.TradeSkillFrameTitleText and _G.TradeSkillFrameTitleText:GetText()
	if type(title) == 'string' and title ~= '' then
		return title
	end
	return nil
end

refreshFavoriteButton = function(frame)
	frame = frame or _G.TradeSkillFrame
	local btn = frame and frame._ravenFavorite
	if not btn then return end
	local icon = ensureFavoriteIcon(btn)
	local sel = GetTradeSkillSelectionIndex()
	local favorited = false
	if sel and sel > 0 then
		local skillType = select(2, GetTradeSkillInfo(sel))
		if skillType and skillType ~= 'header' then
			local id = itemIDFromLink(GetTradeSkillItemLink(sel))
			local line = currentTradeSkillLine()
			local set = line and conf().favorites and conf().favorites[line]
			favorited = id and set and set[id] and true or false
		end
	end
	icon:SetTexture(favorited and FAV_TEX_FILLED or FAV_TEX_OUTLINE)
	icon:SetVertexColor(1, 1, 1)
	icon:Show()
end

toggleFavoriteSelected = function()
	local sel = GetTradeSkillSelectionIndex()
	if not sel or sel < 1 then return end
	local skillType = select(2, GetTradeSkillInfo(sel))
	if not skillType or skillType == 'header' then return end
	local id = itemIDFromLink(GetTradeSkillItemLink(sel))
	local line = currentTradeSkillLine()
	if not (id and line) then return end
	local db = conf()
	if type(db.favorites) ~= 'table' then
		db.favorites = {}
	end
	if not db.favorites[line] then
		db.favorites[line] = {}
	end
	local set = db.favorites[line]
	if set[id] then
		set[id] = nil
	else
		set[id] = true
	end
	if not next(set) then
		db.favorites[line] = nil
	end
	refreshFavoriteButton(_G.TradeSkillFrame)
	if _G.TradeSkillFrame_Update then
		_G.TradeSkillFrame_Update()
	end
end

local function listLearnedTradeSkills()
	local out = {}
	local section
	local n = GetNumSkillLines and GetNumSkillLines() or 0
	for i = 1, n do
		local name, isHeader = GetSkillLineInfo(i)
		if isHeader then
			section = name
		elseif name and (section == 'Professions' or section == 'Secondary Skills') and not PROF_NAV_SKIP[name] then
			local spell = PROF_OPEN_SPELL[name] or name
			if GetSpellInfo(spell) then
				out[#out + 1] = { skill = name, spell = spell }
			end
		end
	end
	return out
end

local function refreshProfessionNav(frame)
	local nav = frame and frame._ravenProfNav
	if not nav then return end

	local current = currentTradeSkillLine()
	local list = listLearnedTradeSkills()
	local inCombat = InCombatLockdown and InCombatLockdown()
	local x = 0
	local gap = 4
	local btnH = 18

	for i, entry in ipairs(list) do
		local btn = nav.buttons[i]
		if not btn then
			if inCombat then break end
			-- LeftButtonUp only: AnyDown+AnyUp double-fires secure cast → open then instant close.
			btn = CreateFrame('Button', 'ElvUI_RavenTS_Prof' .. i, nav, 'SecureActionButtonTemplate')
			btn:SetHeight(btnH)
			btn:RegisterForClicks('LeftButtonUp')
			S:HandleButton(btn)
			-- SecureActionButtonTemplate has no usable FontString; HandleButton leaves 1×1 stub.
			local fs = btn:CreateFontString(nil, 'OVERLAY')
			fs:SetFont(E.media.normFont, 12, '')
			fs:SetPoint('CENTER', btn, 'CENTER', 0, 0)
			btn:SetFontString(fs)
			btn.Text = fs
			btn:HookScript('PostClick', function()
				if frame and frame._ravenProfNav and not (InCombatLockdown and InCombatLockdown()) then
					if _G.C_Timer and _G.C_Timer.After then
						_G.C_Timer.After(0.15, function()
							refreshProfessionNav(frame)
						end)
					end
				end
			end)
			nav.buttons[i] = btn
		end

		-- Fix buttons created before this patch (AnyDown double-fire + 1×1 FontString).
		btn:RegisterForClicks('LeftButtonUp')
		local fs = btn.Text
		if not fs or (fs.GetHeight and (fs:GetHeight() or 0) < 8) then
			fs = btn:CreateFontString(nil, 'OVERLAY')
			fs:SetFont(E.media.normFont, 12, '')
			fs:SetPoint('CENTER', btn, 'CENTER', 0, 0)
			btn:SetFontString(fs)
			btn.Text = fs
		end

		local active = current and (current == entry.skill or current == entry.spell)
		if not inCombat then
			btn:SetAttribute('type', 'spell')
			btn:SetAttribute('spell', entry.spell)
			btn:Show()
		end

		fs:SetText(entry.skill)
		local textW = fs:GetStringWidth() or 40
		local btnW = math_max(60, math_floor(textW + 20))
		btn:SetWidth(btnW)
		btn:ClearAllPoints()
		btn:SetPoint('LEFT', nav, 'LEFT', x, 0)
		x = x + btnW + gap

		if active then
			if btn.SetBackdropBorderColor then
				btn:SetBackdropBorderColor(0.9, 0.75, 0.2)
			end
			fs:SetTextColor(1, 0.82, 0)
		else
			if btn.SetBackdropBorderColor then
				btn:SetBackdropBorderColor(unpack(E.media.bordercolor))
			end
			fs:SetTextColor(0.9, 0.9, 0.9)
		end
		btn._ravenSkill = entry.skill
		btn._ravenSpell = entry.spell
	end

	for i = #list + 1, #nav.buttons do
		local btn = nav.buttons[i]
		if btn and not inCombat then
			btn:Hide()
			btn:SetAttribute('type', nil)
			btn:SetAttribute('spell', nil)
		elseif btn then
			btn:Hide()
		end
	end

	nav:SetWidth(math_max(1, x - gap))
end

local function createProfessionNav(frame)
	if frame._ravenProfNav then
		refreshProfessionNav(frame)
		return
	end
	if InCombatLockdown and InCombatLockdown() then return end

	local nav = CreateFrame('Frame', 'ElvUI_RavenTS_ProfNav', frame)
	nav:SetPoint('TOPLEFT', frame, 'TOPLEFT', 20, -28)
	nav:SetSize(400, 18)
	nav.buttons = {}
	frame._ravenProfNav = nav
	refreshProfessionNav(frame)
end

local function rebuildProductIndex()
	if rebuildingIndex then return end
	rebuildingIndex = true
	wipe(productIndex)
	local restore = filter.makeable and TradeSkillOnlyShowMakeable
	if restore then
		suppressRavenUpdate = true
		pcall(TradeSkillOnlyShowMakeable, false)
	end
	local line = currentTradeSkillLine()
	for i = 1, GetNumTradeSkills() or 0 do
		local ok, _, skillType = skillRowValid(i)
		if ok and skillType ~= 'header' then
			local id = itemIDFromLink(GetTradeSkillItemLink(i))
			if id then
				productIndex[id] = i
				if line then
					craftByItem[id] = line
				end
			end
		end
	end
	if restore then
		pcall(TradeSkillOnlyShowMakeable, true)
		suppressRavenUpdate = false
	end
	rebuildingIndex = false
end

local function ravenTradeSkillUpdate()
	if suppressRavenUpdate then return end
	if not _G.TradeSkillFrame or not _G.TradeSkillFrame:IsShown() then return end
	refreshProfessionNav(_G.TradeSkillFrame)
	ensureSkillButtons()
	if not next(productIndex) then
		rebuildProductIndex()
	end
	buildFiltered()

	local num = #filtered
	local height = _G.TRADE_SKILL_HEIGHT or ROW_HEIGHT
	FauxScrollFrame_Update(_G.TradeSkillListScrollFrame, num, DISPLAYED, height)

	local offset = FauxScrollFrame_GetOffset(_G.TradeSkillListScrollFrame) or 0
	local selection = GetTradeSkillSelectionIndex() or 0
	if _G.TradeSkillHighlightFrame then
		_G.TradeSkillHighlightFrame:Hide()
	end

	for i = 1, DISPLAYED do
		local btn = _G['TradeSkillSkill' .. i]
		local idx = filtered[i + offset]
		if btn and idx == FAV_HEADER then
			local expanded = conf().favExpanded ~= false
			local text = 'Favorites'
			btn._ravenFavHeader = true
			btn:SetID(0)
			local fs = _G['TradeSkillSkill' .. i .. 'Text'] or (btn.Text or btn:GetFontString())
			if btn.SetText then btn:SetText(text) end
			if fs and fs.SetText then
				fs:SetText(text)
				fs:SetTextColor(1, 0.82, 0)
			end
			if not btn.ravenHeaderBg then
				local bg = btn:CreateTexture(nil, 'BACKGROUND')
				bg:SetAllPoints(btn)
				bg:SetColorTexture(0.40, 0.30, 0.05, 0.55)
				btn.ravenHeaderBg = bg
			end
			btn.ravenHeaderBg:Show()
			btn:SetNormalTexture(expanded and E.Media.Textures.MinusButton or E.Media.Textures.PlusButton)
			local normal = btn.GetNormalTexture and btn:GetNormalTexture()
			if normal then normal:SetPoint('LEFT', 2, 1); normal:SetSize(14, 14) end
			local highlight = _G['TradeSkillSkill' .. i .. 'Highlight']
			if highlight then highlight:SetTexture('') end
			btn:Show()
		else
			local rowOk = idx and skillRowValid(idx)
			if btn and idx and rowOk then
				btn._ravenFavHeader = nil
				local skillName, skillType, numAvailable, isExpanded = GetTradeSkillInfo(idx)
				local color = (_G.TradeSkillTypeColor and _G.TradeSkillTypeColor[skillType]) or { r = 1, g = 1, b = 1 }
				local text = skillName or ''
				if numAvailable and numAvailable > 0 then
					text = text .. ' [' .. numAvailable .. ']'
				end

				btn:SetID(idx)
				local fs = _G['TradeSkillSkill' .. i .. 'Text'] or (btn.Text or btn:GetFontString())
				if btn.SetText then
					btn:SetText(text)
				end
				if fs and fs.SetText then
					fs:SetText(text)
					fs:SetTextColor(color.r, color.g, color.b)
				elseif btn.GetFontString then
					local g = btn:GetFontString()
					if g then
						g:SetTextColor(color.r, color.g, color.b)
					end
				end

				if not btn.ravenHeaderBg then
					local bg = btn:CreateTexture(nil, 'BACKGROUND')
					bg:SetAllPoints(btn)
					bg:SetColorTexture(0.40, 0.30, 0.05, 0.55)
					btn.ravenHeaderBg = bg
				end

				local normal = btn.GetNormalTexture and btn:GetNormalTexture()
				if skillType == 'header' then
					btn.ravenHeaderBg:Show()
					btn:SetNormalTexture(isExpanded and E.Media.Textures.MinusButton or E.Media.Textures.PlusButton)
					if normal then normal:SetPoint('LEFT', 2, 1); normal:SetSize(14, 14) end
				else
					btn.ravenHeaderBg:Hide()
					btn:SetNormalTexture('')
				end

				local highlight = _G['TradeSkillSkill' .. i .. 'Highlight']
				if highlight then
					if skillType == 'header' then
						highlight:SetTexture('')
					else
						highlight:SetTexture(E.Media.Textures.Highlight)
						highlight:SetAlpha(0.3)
					end
				end

				if idx == selection and _G.TradeSkillHighlightFrame then
					local hf = _G.TradeSkillHighlightFrame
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
					local hl = _G.TradeSkillHighlight
					if hl then
						hl:SetTexture(E.Media.Textures.Highlight)
						hl:SetVertexColor(0.40, 0.60, 0.90)
						hl:SetAlpha(0.35)
						hl:SetAllPoints(hf)
					end
				end

				btn:Show()
			elseif btn then
				btn._ravenFavHeader = nil
				btn:Hide()
			end
		end
	end

	-- collapse-all button state
	local collapse = _G.TradeSkillCollapseAllButton
	if collapse then
		if collapse.collapsed then
			collapse:SetNormalTexture(E.Media.Textures.PlusButton)
		else
			collapse:SetNormalTexture(E.Media.Textures.MinusButton)
		end
	end

	refreshFavoriteButton(_G.TradeSkillFrame)
end

local function refreshList()
	if _G.TradeSkillFrame and _G.TradeSkillFrame:IsShown() then
		FauxScrollFrame_SetOffset(_G.TradeSkillListScrollFrame, 0)
		if _G.TradeSkillListScrollFrameScrollBar then
			_G.TradeSkillListScrollFrameScrollBar:SetValue(0)
		end
		ravenTradeSkillUpdate()
	end
end

local function findTradeSkillByItemID(itemID)
	if not itemID then return nil end
	if not next(productIndex) then
		rebuildProductIndex()
	end
	return productIndex[itemID]
end

local function jumpToTradeSkill(skillIndex)
	if not skillIndex then return end
	-- Индекс из полного списка → снимаем Have materials, иначе Select попадёт мимо.
	if filter.makeable then
		applyMakeable(false)
		local frame = _G.TradeSkillFrame
		if frame and frame._ravenMakeable then
			frame._ravenMakeable:SetChecked(false)
		end
	end
	SelectTradeSkill(skillIndex)
	if _G.TradeSkillFrame_SetSelection then
		_G.TradeSkillFrame_SetSelection(skillIndex)
	end
	buildFiltered()
	local pos
	for i, idx in ipairs(filtered) do
		if idx == skillIndex then
			pos = i
			break
		end
	end
	local list = _G.TradeSkillListScrollFrame
	if pos and list then
		local maxOff = math_max(0, #filtered - DISPLAYED)
		local offset = math_min(maxOff, math_max(0, pos - 1))
		FauxScrollFrame_SetOffset(list, offset)
		if _G.TradeSkillListScrollFrameScrollBar then
			local height = _G.TRADE_SKILL_HEIGHT or ROW_HEIGHT
			_G.TradeSkillListScrollFrameScrollBar:SetValue(offset * height)
		end
	end
	ravenTradeSkillUpdate()
end

local function hideReagentOpener()
	if reagentOpener and not (InCombatLockdown and InCombatLockdown()) then
		reagentOpener:Hide()
		reagentOpener:SetParent(UIParent)
	end
end

local function ensureReagentOpener()
	if reagentOpener then return reagentOpener end
	if InCombatLockdown and InCombatLockdown() then return nil end
	local o = CreateFrame('Button', 'ElvUI_RavenTS_ReagentOpen', UIParent, 'SecureActionButtonTemplate')
	o:SetFrameStrata('FULLSCREEN_DIALOG')
	-- Up only: AnyDown+AnyUp double-casts → Engineering opens then instantly closes (same as prof nav).
	o:RegisterForClicks('LeftButtonUp', 'RightButtonUp')
	o:Hide()
	o:SetScript('OnLeave', function(self)
		GameTooltip:Hide()
		-- Delay: moving between parent reagent and this child must not drop the overlay.
		if InCombatLockdown and InCombatLockdown() then return end
		if _G.C_Timer and _G.C_Timer.After then
			_G.C_Timer.After(0.05, function()
				if not reagentOpener then return end
				if reagentOpener:IsMouseOver() then return end
				local p = reagentOpener:GetParent()
				if p and p.IsMouseOver and p:IsMouseOver() then return end
				hideReagentOpener()
			end)
		else
			hideReagentOpener()
		end
	end)
	o:SetScript('OnEnter', function(self)
		if not GameTooltip then return end
		GameTooltip:SetOwner(self, 'ANCHOR_RIGHT')
		GameTooltip:AddLine(self._tipSpell or 'Profession')
		GameTooltip:AddLine('Click: switch profession and open recipe', 0.4, 0.8, 1, true)
		GameTooltip:Show()
	end)
	o:HookScript('PostClick', function(self)
		-- TRADE_SKILL_SHOW / OnShow finishes the jump via pendingJumpItemID
		if not (InCombatLockdown and InCombatLockdown()) then
			self:Hide()
		end
	end)
	reagentOpener = o
	return o
end

-- Raven: CastSpellByName from addon Lua does not open professions — need SecureActionButton.
local function placeReagentOpener(host, spellName, itemID)
	if not host or not spellName or not itemID then return end
	if InCombatLockdown and InCombatLockdown() then return end
	local o = ensureReagentOpener()
	if not o then return end
	pendingJumpItemID = itemID
	o._tipSpell = spellName
	o:SetAttribute('type', 'spell')
	o:SetAttribute('spell', spellName)
	o:SetParent(host)
	o:SetFrameLevel((host:GetFrameLevel() or 1) + 20)
	o:ClearAllPoints()
	o:SetAllPoints(host)
	o:Show()
end

local function tryFinishPendingJump()
	local want = pendingJumpItemID
	if not want then return end
	rebuildProductIndex()
	local skill = productIndex[want]
	if skill then
		pendingJumpItemID = nil
		pcall(jumpToTradeSkill, skill)
	end
	-- if not found: leave pending; user may have opened wrong profession
end

local function reagentItemID(sel, ri)
	return itemIDFromLink(GetTradeSkillReagentItemLink(sel, ri))
end

local function hookTradeSkillReagents()
	local maxR = _G.MAX_TRADE_SKILL_REAGENTS or 8
	for i = 1, maxR do
		local btn = _G['TradeSkillReagent' .. i]
		if btn and not btn._ravenReagentJump then
			btn._ravenReagentJump = true
			btn:RegisterForClicks('LeftButtonUp', 'RightButtonUp')
			btn:HookScript('OnClick', function(self, button)
				-- Soft-fail: never throw — errors here used to leave mouse dead on the frame.
				pcall(function()
					if button ~= 'RightButton' then return end
					local sel = GetTradeSkillSelectionIndex()
					if not sel or sel < 1 then return end
					local ri = self:GetID() or i
					local itemID = reagentItemID(sel, ri)
					local skill = findTradeSkillByItemID(itemID)
					if skill then
						jumpToTradeSkill(skill)
					end
					-- Cross-profession: Secure overlay from OnEnter handles the click.
				end)
			end)
			btn:HookScript('OnEnter', function(self)
				local ok = pcall(function()
					local sel = GetTradeSkillSelectionIndex()
					if not sel or sel < 1 then return end
					local ri = self:GetID() or i
					local itemID = reagentItemID(sel, ri)
					if not itemID then
						hideReagentOpener()
						return
					end

					local skill = findTradeSkillByItemID(itemID)
					if skill then
						hideReagentOpener()
						if GameTooltip then
							GameTooltip:AddLine(' ')
							GameTooltip:AddLine('Right-click: open recipe', 0.4, 0.8, 1)
							GameTooltip:Show()
						end
						return
					end

					local other = craftByItem[itemID]
					local cur = currentTradeSkillLine()
					if other and other ~= cur then
						-- Overlay stays while cursor is on reagent (child of this button).
						placeReagentOpener(self, other, itemID)
						if GameTooltip then
							GameTooltip:AddLine(' ')
							GameTooltip:AddLine('Click: open ' .. other, 0.4, 0.8, 1)
							GameTooltip:Show()
						end
					else
						hideReagentOpener()
						if GameTooltip then
							GameTooltip:AddLine(' ')
							GameTooltip:AddLine('Not crafted by this profession', 0.6, 0.6, 0.6)
							GameTooltip:Show()
						end
					end
				end)
				if not ok then
					hideReagentOpener()
				end
			end)
		end
	end
end

local function createFilters(frame)
	if frame._ravenTSFilters then return end
	frame._ravenTSFilters = true

	local db = conf()
	filter.makeable = db.makeable and true or false
	filter.skillup = db.skillup and true or false

	-- Галки слева от правого края / рядом со скиллбаром (не у Close).
	local skillup = CreateFrame('CheckButton', 'ElvUI_RavenTS_SkillUp', frame, 'UICheckButtonTemplate')
	skillup:Size(24, 24)
	skillup:SetPoint('TOPLEFT', frame, 'TOPLEFT', 360, -42)
	skillup:SetChecked(filter.skillup)
	S:HandleCheckBox(skillup)
	local skillupText = skillup.Text or _G[skillup:GetName() .. 'Text']
	if skillupText then
		skillupText:SetText('Improves skill')
		skillupText:SetTextColor(1, 0.82, 0)
	else
		local fs = skillup:CreateFontString(nil, 'OVERLAY', 'GameFontHighlight')
		fs:SetPoint('LEFT', skillup, 'RIGHT', 2, 1)
		fs:SetText('Improves skill')
		fs:SetTextColor(1, 0.82, 0)
		skillupText = fs
	end
	skillup:SetScript('OnClick', function(self)
		filter.skillup = self:GetChecked() and true or false
		conf().skillup = filter.skillup
		refreshList()
	end)

	local makeable = CreateFrame('CheckButton', 'ElvUI_RavenTS_HaveMats', frame, 'UICheckButtonTemplate')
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
		if origUpdate then origUpdate() end
	end)

	local search = CreateFrame('EditBox', 'ElvUI_RavenTS_Search', frame, 'InputBoxTemplate')
	search:SetAutoFocus(false)
	search:Size(220, 20)
	search:SetPoint('BOTTOMLEFT', frame, 'BOTTOMLEFT', 20, 16)
	search:SetText('')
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

	frame._ravenMakeable = makeable
	frame._ravenSkillUp = skillup
	frame._ravenSearch = search
end

local function layoutWide(frame)
	-- Сток: узкий стол (list сверху, detail снизу). Референс: list | detail.
	frame:SetSize(720, 480)
	if frame.backdrop then
		frame.backdrop:ClearAllPoints()
		frame.backdrop:SetAllPoints()
	end

	local list = _G.TradeSkillListScrollFrame
	local detail = _G.TradeSkillDetailScrollFrame
	local rank = _G.TradeSkillRankFrame
	local expand = _G.TradeSkillExpandButtonFrame

	-- Profession switcher sits under the title; rank bar drops one row.
	if frame._ravenProfNav then
		frame._ravenProfNav:ClearAllPoints()
		frame._ravenProfNav:SetPoint('TOPLEFT', frame, 'TOPLEFT', 20, -28)
	end

	if rank then
		rank:ClearAllPoints()
		rank:SetPoint('TOPLEFT', frame, 'TOPLEFT', 24, -52)
		rank:Size(320, 16)
	end

	if expand then
		expand:ClearAllPoints()
		expand:SetPoint('TOPLEFT', frame, 'TOPLEFT', 16, -76)
	end

	if _G.TradeSkillSubClassDropDown then
		_G.TradeSkillSubClassDropDown:ClearAllPoints()
		_G.TradeSkillSubClassDropDown:SetPoint('TOPLEFT', frame, 'TOPLEFT', 16, -96)
	end
	if _G.TradeSkillInvSlotDropDown then
		_G.TradeSkillInvSlotDropDown:ClearAllPoints()
		_G.TradeSkillInvSlotDropDown:SetPoint('LEFT', _G.TradeSkillSubClassDropDown, 'RIGHT', -10, 0)
	end

	if list then
		-- Место слева под скроллбар.
		list:ClearAllPoints()
		list:SetPoint('TOPLEFT', frame, 'TOPLEFT', 34, -128)
		list:SetPoint('BOTTOMLEFT', frame, 'BOTTOMLEFT', 34, 48)
		list:SetWidth(320)
	end

	local listSB = _G.TradeSkillListScrollFrameScrollBar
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

	-- Низ справа L→R: Create All | < qty > | Create | Exit
	local cancel = _G.TradeSkillCancelButton
	local create = _G.TradeSkillCreateButton
	local createAll = _G.TradeSkillCreateAllButton
	local dec = _G.TradeSkillDecrementButton
	local inc = _G.TradeSkillIncrementButton
	local qty = _G.TradeSkillInputBox

	if cancel then
		cancel:ClearAllPoints()
		cancel:SetPoint('BOTTOMRIGHT', frame, 'BOTTOMRIGHT', -20, 16)
	end
	if create and cancel then
		create:ClearAllPoints()
		create:SetPoint('RIGHT', cancel, 'LEFT', -8, 0)
	end
	if inc and create then
		inc:ClearAllPoints()
		inc:SetPoint('RIGHT', create, 'LEFT', -6, 0)
	end
	if qty and inc then
		qty:ClearAllPoints()
		qty:SetPoint('RIGHT', inc, 'LEFT', -2, 0)
		qty:SetWidth(36)
	end
	if dec and qty then
		dec:ClearAllPoints()
		dec:SetPoint('RIGHT', qty, 'LEFT', -2, 0)
	end
	if createAll and dec then
		createAll:ClearAllPoints()
		createAll:SetPoint('RIGHT', dec, 'LEFT', -10, 0)
	end

	-- Галки: правее скиллбара, не у Close.
	if frame._ravenSkillUp and rank then
		frame._ravenSkillUp:ClearAllPoints()
		frame._ravenSkillUp:SetPoint('LEFT', rank, 'RIGHT', 28, 0)
	elseif frame._ravenSkillUp then
		frame._ravenSkillUp:ClearAllPoints()
		frame._ravenSkillUp:SetPoint('TOPLEFT', frame, 'TOPLEFT', 360, -42)
	end
	if frame._ravenMakeable and frame._ravenSkillUp then
		local st = frame._ravenSkillUp.Text or _G['ElvUI_RavenTS_SkillUpText']
		frame._ravenMakeable:ClearAllPoints()
		if st then
			frame._ravenMakeable:SetPoint('LEFT', st, 'RIGHT', 16, 0)
		else
			frame._ravenMakeable:SetPoint('LEFT', frame._ravenSkillUp, 'RIGHT', 110, 0)
		end
	end

	if _G.TradeSkillHorizontalBarLeft then
		_G.TradeSkillHorizontalBarLeft:Hide()
	end

	placeAnnounceButton(frame)
end

function S:Blizzard_TradeSkillUI()
	if not (E.private.skins.blizzard.enable and E.private.skins.blizzard.tradeskill) then return end

	local TradeSkillFrame = _G.TradeSkillFrame
	S:HandleFrame(TradeSkillFrame, true, nil, 11, -12, -32, 76)

	_G.TradeSkillRankFrameBorder:StripTextures()

	local TradeSkillRankFrame = _G.TradeSkillRankFrame
	TradeSkillRankFrame:CreateBackdrop()
	TradeSkillRankFrame:SetStatusBarTexture(E.media.normTex)
	TradeSkillRankFrame:SetStatusBarColor(0.13, 0.35, 0.80)
	E:RegisterStatusBar(TradeSkillRankFrame)

	_G.TradeSkillExpandButtonFrame:StripTextures()

	local TradeSkillCollapseAllButton = _G.TradeSkillCollapseAllButton
	TradeSkillCollapseAllButton:GetNormalTexture():SetPoint('LEFT', 3, 2)
	TradeSkillCollapseAllButton:GetNormalTexture():Size(15)
	TradeSkillCollapseAllButton:SetHighlightTexture(E.ClearTexture)
	TradeSkillCollapseAllButton.SetHighlightTexture = E.noop
	TradeSkillCollapseAllButton:SetDisabledTexture(E.Media.Textures.MinusButton)
	TradeSkillCollapseAllButton.SetDisabledTexture = E.noop
	TradeSkillCollapseAllButton:GetDisabledTexture():SetPoint('LEFT', 3, 2)
	TradeSkillCollapseAllButton:GetDisabledTexture():Size(15)
	TradeSkillCollapseAllButton:GetDisabledTexture():SetDesaturated(true)

	S:HandleDropDownBox(_G.TradeSkillInvSlotDropDown, 140)
	S:HandleDropDownBox(_G.TradeSkillSubClassDropDown, 140)

	_G.TradeSkillFrameTitleText:ClearAllPoints()
	_G.TradeSkillFrameTitleText:Point('TOP', TradeSkillFrame, 'TOP', 0, -18)

	_G.TradeSkillDetailScrollFrame:StripTextures()
	_G.TradeSkillListScrollFrame:StripTextures()
	_G.TradeSkillDetailScrollChildFrame:StripTextures()

	S:HandleScrollBar(_G.TradeSkillListScrollFrameScrollBar)
	S:HandleScrollBar(_G.TradeSkillDetailScrollFrameScrollBar)

	_G.TradeSkillSkillIcon:Size(40)
	_G.TradeSkillSkillIcon:Point('TOPLEFT', 2, -3)

	for i = 1, _G.MAX_TRADE_SKILL_REAGENTS do
		local icon = _G['TradeSkillReagent' .. i .. 'IconTexture']
		local count = _G['TradeSkillReagent' .. i .. 'Count']
		local nameFrame = _G['TradeSkillReagent' .. i .. 'NameFrame']

		S:HandleIcon(icon, true)
		icon:SetDrawLayer('OVERLAY')
		count:SetDrawLayer('OVERLAY')
		nameFrame:SetAlpha(0)
	end

	-- Selection bar: readable but not loud.
	_G.TradeSkillHighlight:SetTexture(E.Media.Textures.Highlight)
	_G.TradeSkillHighlight:SetVertexColor(0.40, 0.60, 0.90)
	_G.TradeSkillHighlight:SetAlpha(0.35)
	if _G.TradeSkillHighlightFrame and not _G.TradeSkillHighlightFrame.ravenSelectBg then
		local bg = _G.TradeSkillHighlightFrame:CreateTexture(nil, 'ARTWORK')
		bg:SetAllPoints(_G.TradeSkillHighlightFrame)
		bg:SetColorTexture(0.18, 0.38, 0.65, 0.28)
		_G.TradeSkillHighlightFrame.ravenSelectBg = bg
	end

	S:HandleButton(_G.TradeSkillCancelButton)
	S:HandleButton(_G.TradeSkillCreateButton)
	S:HandleButton(_G.TradeSkillCreateAllButton)

	-- Raven: Create All считает максимум по реагентам и запускает DoTradeSkill.
	local createAllBtn = _G.TradeSkillCreateAllButton
	if createAllBtn and not createAllBtn._ravenCreateAll then
		createAllBtn._ravenCreateAll = true
		createAllBtn:SetScript('OnClick', function()
			local idx = GetTradeSkillSelectionIndex and GetTradeSkillSelectionIndex()
			if not (idx and idx > 0) then return end
			local makes = math.huge
			local reagents = GetTradeSkillNumReagents and GetTradeSkillNumReagents(idx) or 0
			for i = 1, reagents do
				local _, _, required, have = GetTradeSkillReagentInfo(idx, i)
				required, have = tonumber(required) or 0, tonumber(have) or 0
				if required > 0 then
					local can = math.floor(have / required)
					if can < makes then makes = can end
				end
			end
			if makes == math.huge or makes < 1 then return end
			local made = tonumber(GetTradeSkillNumMade and GetTradeSkillNumMade(idx)) or 1
			if made < 1 then made = 1 end
			local times = math.floor(makes / made)
			if times < 1 then times = 1 end
			pcall(DoTradeSkill, idx, times)
		end)
	end

	S:HandleNextPrevButton(_G.TradeSkillDecrementButton)
	_G.TradeSkillInputBox:Size(36, 16)
	S:HandleEditBox(_G.TradeSkillInputBox)
	S:HandleNextPrevButton(_G.TradeSkillIncrementButton)

	S:HandleCloseButton(_G.TradeSkillFrameCloseButton, TradeSkillFrame.backdrop)
	_G.TradeSkillSkillIcon:CreateBackdrop()

	layoutWide(TradeSkillFrame)
	createProfessionNav(TradeSkillFrame)
	createFilters(TradeSkillFrame)
	createAnnounceButton(TradeSkillFrame)
	createFavoriteButton(TradeSkillFrame)
	ensureSkillButtons()

	-- Stock Update → наш список с фильтрами / большим DISPLAYED.
	origUpdate = _G.TradeSkillFrame_Update
	_G.TradeSkillFrame_Update = function(...)
		if suppressRavenUpdate then return end
		if TradeSkillFrame:IsShown() then
			-- не вызываем полный orig: он рисует только 8 строк по сырому индексу
			ravenTradeSkillUpdate()
		elseif origUpdate then
			origUpdate(...)
		end
	end

	TradeSkillFrame:HookScript('OnShow', function()
		layoutWide(TradeSkillFrame)
		createProfessionNav(TradeSkillFrame)
		refreshProfessionNav(TradeSkillFrame)
		createAnnounceButton(TradeSkillFrame)
		createFavoriteButton(TradeSkillFrame)
		ensureSkillButtons()
		suppressRavenUpdate = true
		applyMakeable(filter.makeable)
		suppressRavenUpdate = false
		wipe(productIndex)
		local function finishOpen()
			if not (TradeSkillFrame:IsShown()) then return end
			rebuildProductIndex()
			refreshList()
			tryFinishPendingJump()
		end
		if _G.C_Timer and _G.C_Timer.After then
			_G.C_Timer.After(0, finishOpen)
			_G.C_Timer.After(0.15, tryFinishPendingJump)
		else
			finishOpen()
		end
	end)

	hooksecurefunc('TradeSkillFrame_SetSelection', function(id)
		refreshFavoriteButton(TradeSkillFrame)
		local ok = pcall(function()
			local skillType = select(2, GetTradeSkillInfo(id))
			if skillType == 'header' then return end

			if _G.TradeSkillSkillIcon:GetNormalTexture() then
				S:HandleIcon(_G.TradeSkillSkillIcon:GetNormalTexture())
			end

			local skillLink = GetTradeSkillItemLink(id)
			if skillLink then
				local _, _, quality = GetItemInfo(skillLink)
				if quality and quality > 1 then
					local r, g, b = GetItemQualityColor(quality)
					if _G.TradeSkillSkillIcon.backdrop then
						_G.TradeSkillSkillIcon.backdrop:SetBackdropBorderColor(r, g, b)
					end
					_G.TradeSkillSkillName:SetTextColor(r, g, b)
				else
					if _G.TradeSkillSkillIcon.backdrop then
						_G.TradeSkillSkillIcon.backdrop:SetBackdropBorderColor(unpack(E.media.bordercolor))
					end
					_G.TradeSkillSkillName:SetTextColor(1, 1, 1)
				end
			end

			for i = 1, GetTradeSkillNumReagents(id) or 0 do
				local _, _, reagentCount, playerReagentCount = GetTradeSkillReagentInfo(id, i)
				local reagentLink = GetTradeSkillReagentItemLink(id, i)
				local name = _G['TradeSkillReagent' .. i .. 'Name']
				local icon = _G['TradeSkillReagent' .. i .. 'IconTexture']
				local itemID = itemIDFromLink(reagentLink)
				local jumpable = itemID and findTradeSkillByItemID(itemID)
				local otherProf = itemID and craftByItem[itemID]
				local cur = currentTradeSkillLine()
				local cross = otherProf and otherProf ~= cur and not jumpable
				if reagentLink then
					local _, _, quality = GetItemInfo(reagentLink)
					if quality and quality > 1 then
						local r, g, b = GetItemQualityColor(quality)
						if icon and icon.backdrop then
							icon.backdrop:SetBackdropBorderColor(r, g, b)
						end
						if name then
							if playerReagentCount < reagentCount then
								name:SetTextColor(0.5, 0.5, 0.5)
							else
								name:SetTextColor(r, g, b)
							end
						end
					elseif icon and icon.backdrop then
						icon.backdrop:SetBackdropBorderColor(unpack(E.media.bordercolor))
					end
				end
				-- Same profession — cyan. Other profession (e.g. Eng bolts in Survival) — orange.
				if jumpable and name then
					name:SetTextColor(0.4, 0.85, 1)
				elseif cross and name then
					name:SetTextColor(1.0, 0.75, 0.2)
				end
			end
		end)
		if not ok then
			hideReagentOpener()
		end
	end)

	hookTradeSkillReagents()
	applyMakeable(filter.makeable)
end

S:AddCallbackForAddon('Blizzard_TradeSkillUI')
