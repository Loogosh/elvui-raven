local E, L, V, P, G = unpack(ElvUI)
local M = E:GetModule('Minimap')

local _G = _G
local ipairs = ipairs
local pairs = pairs
local wipe = wipe
local floor = math.floor
local ceil = math.ceil
local strfind = string.find
local strlower = string.lower
local tinsert = table.insert
local CreateFrame = CreateFrame
local Minimap = _G.Minimap
local UIParent = _G.UIParent

-- Панель кнопок под Guild/Friends. Родитель только сама кнопка — никогда не UIParent/ElvUIParent.

local IGNORED = {
	'Note', 'JQuest', 'Naut_', 'MinimapIcon', 'GatherMatePin', 'WestPointer',
	'Chinchilla_', 'SmartMinimapZoom', 'QuestieNote', 'QuestieFrame', -- pins ≠ LibDBIcon
	'smm', 'pfMiniMapPin',
	'MiniMapBattlefieldFrame', 'GatherNote', 'MiniNotePOI', 'FWGMinimapPOI',
	'RecipeRadarMinimapIcon', 'MiniMapTracking', 'CartographerNotesPOI',
	'MinimapZoom', 'MiniMapMail', 'GameTimeFrame', 'TimeManagerClock',
	'ElvConfigToggle', 'MinimapPanel', 'ElvUI_Minimap', 'MinimapBackdrop',
	'MiniMapWorldMap', 'FeedbackUI', 'MinimapZone', 'MinimapBorder',
	'ElvUI_MinimapHolder', 'MinimapCluster', 'HelpOpen', 'QueueStatus',
	'RavenMMButtons', 'RavenMMToggle', 'MiniMapTrackingFrame',
	'ElvUIParent', 'UIParent', 'WorldFrame',
	'LFTMinimapButton', 'MiniMapLFGFrame', -- самоскрывающиеся → пустой слот
	-- НЕ добавлять голый 'Minimap' — режет MinimapShopFrame (Raven Shop)
}

-- Exact / prefix names that are map pins, not addon buttons (must stay on Minimap).
local IGNORED_EXACT_EXTRA = {
	QuestieFrameGroup = true,
}

-- точное совпадение имён (не префикс)
local IGNORED_EXACT = {
	Minimap = true,
	MinimapBackdrop = true,
	MinimapCluster = true,
}

local FORBIDDEN_PARENTS = {}

local known = {}
local collected = {}
local panel, toggle
local placed = {} -- name -> true

local function db()
	local mm = E.db.general.minimap
	mm.addonButtons = mm.addonButtons or {}
	local conf = mm.addonButtons
	if conf.enable == nil then conf.enable = true end
	conf.position = 'bottom'
	if not conf.rowSize then conf.rowSize = 6 end
	if not conf.spacing then conf.spacing = 3 end
	if conf.showDefault == nil then conf.showDefault = false end
	if conf.hideInCombat == nil then conf.hideInCombat = true end
	return conf
end

local function tablePartialMatch(list, needle)
	local low = strlower(needle)
	for _, v in ipairs(list) do
		if strfind(low, strlower(v), 1, true) == 1 then
			return true
		end
	end
end

local function isForbiddenFrame(frame)
	if not frame then return true end
	if FORBIDDEN_PARENTS[frame] then return true end
	local n = frame.GetName and frame:GetName()
	if n then
		if IGNORED_EXACT[n] or IGNORED_EXACT_EXTRA[n] then return true end
		if tablePartialMatch(IGNORED, n) then return true end
	end
	local w = frame.GetWidth and frame:GetWidth()
	-- защита: никогда не трогаем огромные фреймы (UIParent и т.п.)
	if w and w > 80 then return true end
	return false
end

-- Undo a bad grab: Questie map pins / similar must live on Minimap.
local function restoreStolenPins()
	if not panel then return end
	local ok, children = pcall(function() return { panel:GetChildren() } end)
	if not ok then return end
	for _, child in ipairs(children) do
		local name = child.GetName and child:GetName()
		if name and (IGNORED_EXACT_EXTRA[name] or tablePartialMatch(IGNORED, name)) then
			known[name] = nil
			placed[name] = nil
			child:SetParent(Minimap)
			child:SetScale(1)
			-- Questie repositions on its own OnUpdate; just don't keep them in the bar.
		end
	end
end

local function isButtonCandidate(frame)
	if isForbiddenFrame(frame) then return false end
	if not frame.GetName or not frame:GetName() then return false end
	local w, h = frame:GetWidth(), frame:GetHeight()
	if not w or not h or w > 40 or h > 40 or w < 8 or h < 8 then return false end

	local obj = frame.GetObjectType and frame:GetObjectType()
	local n = strlower(frame:GetName())
	if obj == 'Button' then
		return frame:GetScript('OnClick') or frame:GetScript('OnMouseDown') or frame:GetScript('OnMouseUp')
	end
	if obj == 'Frame' then
		-- MinimapShopFrame (Raven Shop) и подобные — без "button" в имени
		if strfind(n, 'icon', 1, true) or strfind(n, 'button', 1, true) or strfind(n, 'shop', 1, true) then
			return true
		end
	end
	return false
end

local function remember(name)
	if name and not tablePartialMatch(IGNORED, name) then
		known[name] = true
	end
end

-- Scan children of a container. The container itself may be in FORBIDDEN_PARENTS
-- (Minimap!) — that must NOT abort the child walk, only block collecting the root.
local function findButtons(frame)
	if not frame then return end
	local ok, children = pcall(function() return { frame:GetChildren() } end)
	if not ok then return end
	for _, child in ipairs(children) do
		local name = child.GetName and child:GetName()
		if name and isButtonCandidate(child) then
			remember(name)
		end
	end
end

local function rememberIfButton(name)
	local f = _G[name]
	if f and not isForbiddenFrame(f) then
		local w = f:GetWidth()
		if w and w <= 40 and w >= 8 then
			remember(name)
		end
	end
end

local function scan()
	findButtons(Minimap)
	findButtons(_G.MinimapBackdrop)
	if panel then findButtons(panel) end

	-- Explicit known addon buttons (Questie was missing; Minimap scan used to abort).
	for _, name in ipairs({
		'LibDBIcon10_BigWigs', 'LibDBIcon10_WeakAuras', 'LibDBIcon10_Details',
		'LibDBIcon10_DetailsStreamer', 'LibDBIcon10_Questie',
		'EBC_Minimap',
		'MinimapShopFrame', -- Raven Shop
		-- LFTMinimapButton НЕ берём: сам прячется → дырка во 2 слоте
	}) do
		rememberIfButton(name)
	end

	-- Catch any other LibDBIcon-1.0 buttons (LibDBIcon10_<addonName>).
	for name, frame in pairs(_G) do
		if type(name) == 'string' and type(frame) == 'table'
			and strfind(name, 'LibDBIcon10_', 1, true) == 1
			and frame.GetObjectType and frame:GetObjectType() == 'Button' then
			rememberIfButton(name)
		end
	end

	known['LFTMinimapButton'] = nil -- на случай если уже запомнили

	wipe(collected)
	for name in pairs(known) do
		local f = _G[name]
		if f and not isForbiddenFrame(f) then
			tinsert(collected, name)
		else
			known[name] = nil
		end
	end
	table.sort(collected)
end

local function buttonSize()
	local conf = db()
	local spacing = tonumber(conf.spacing) or 3
	local row = tonumber(conf.rowSize) or 6
	local mm = E.MinimapSize or Minimap:GetWidth() or 175
	return (mm - spacing * (row + 1)) / row
end

local function layoutPanel()
	if not panel or not toggle then return end
	local conf = db()
	local spacing = tonumber(conf.spacing) or 3
	local row = tonumber(conf.rowSize) or 6
	local n = math.max(#collected, 1)
	local bs = buttonSize()
	local rows = ceil(n / row)
	local mmW = (E.MinimapSize or Minimap:GetWidth() or 175) * (E.db.general.minimap.scale or 1)
	local holder = M.MapHolder or Minimap
	local dt = _G.MinimapPanel

	panel:ClearAllPoints()
	toggle:ClearAllPoints()
	panel:SetParent(UIParent)
	panel:SetFrameStrata('MEDIUM')
	-- LibDBIcon жёстко держит level=Minimap+8 (~8) и игнорит SetFrameLevel —
	-- фон панели обязан быть НИЖЕ 8, иначе иконки «под стеклом».
	panel:SetFrameLevel(1)
	if panel.backdrop then
		panel.backdrop:SetFrameLevel(0)
	end
	toggle:SetParent(UIParent)
	toggle:SetFrameStrata('MEDIUM')
	toggle:SetFrameLevel(10)

	panel:SetSize(mmW, rows * (bs + spacing) + spacing)

	local anchor = (dt and dt:IsShown()) and dt or holder
	toggle:SetPoint('TOP', anchor, 'BOTTOM', 0, -1)
	panel:SetPoint('TOP', toggle, 'BOTTOM', 0, -2)
end

local function setArrowTex()
	if not toggle then return end
	local open = panel and panel:IsShown()
	local tex = E.Media.Textures.ArrowUp or E.Media.Textures.ArrowRight
	toggle:SetNormalTexture(tex)
	toggle:SetPushedTexture(tex)
	local nt = toggle:GetNormalTexture()
	if nt then
		if open then
			nt:SetTexCoord(0, 1, 0, 1)
		else
			nt:SetTexCoord(0, 1, 1, 0)
		end
		nt:SetVertexColor(0.9, 0.9, 0.9)
		nt:ClearAllPoints()
		nt:SetPoint('CENTER')
		nt:SetSize(12, 12)
	end
end

local function neutralize(frame)
	if not frame or frame._ravenMMHooked then return end
	frame._ravenMMHooked = true
	frame:SetScript('OnDragStart', nil)
	frame:SetScript('OnDragStop', nil)
	-- не трогаем OnUpdate у всего подряд — только обнуляем якорь через ClearAllPoints в place
end

local function placeButton(index, frame)
	if not frame or not panel or isForbiddenFrame(frame) then return end

	local conf = db()
	local spacing = tonumber(conf.spacing) or 3
	local row = tonumber(conf.rowSize) or 6
	local bs = buttonSize()
	local rowIndex = floor((index - 1) / row)
	local colIndex = (index - 1) % row
	local name = frame:GetName()

	neutralize(frame)

	-- только сама кнопка. Level не трогаем у LibDBIcon (всё равно откатит к ~8).
	frame:SetParent(panel)
	frame:ClearAllPoints()
	frame:SetScript('OnDragStart', nil)
	frame:SetScript('OnDragStop', nil)

	local x = spacing + colIndex * (bs + spacing) + bs / 2
	local y = -(spacing + rowIndex * (bs + spacing) + bs / 2)
	frame:SetPoint('CENTER', panel, 'TOPLEFT', x, y)

	local scale = bs / math.max(frame:GetWidth(), frame:GetHeight(), 1)
	if scale > 1 then scale = 1 end
	if scale < 0.4 then scale = 0.4 end
	frame:SetScale(scale)

	-- не-LibDBIcon кнопки можно поднять над фоном
	local nlow = strlower(name or '')
	if not strfind(nlow, 'libdbicon', 1, true) then
		frame:SetFrameStrata('MEDIUM')
		frame:SetFrameLevel(12)
	end

	if panel:IsShown() then
		frame:Show()
	else
		frame:Hide()
	end

	placed[name] = true
end

local function hideAllPlaced()
	for name in pairs(placed) do
		local frame = _G[name]
		if frame and not isForbiddenFrame(frame) then
			frame:Hide()
		end
	end
end

local function showAllPlaced()
	for name in pairs(placed) do
		local frame = _G[name]
		if frame and not isForbiddenFrame(frame) then
			frame:Show()
		end
	end
end

function M:ProcessMinimapAddonButtons()
	local conf = db()
	if not conf.enable or not panel then
		if toggle then toggle:Hide() end
		if panel then panel:Hide() end
		hideAllPlaced()
		return
	end

	-- на всякий: если кто-то снова прицепил UI к панели — вернуть
	local ep = _G.ElvUIParent or E.UIParent
	if ep and ep.GetParent and ep:GetParent() == panel then
		ep:SetParent(UIParent)
		ep:Show()
	end

	restoreStolenPins()
	scan()
	layoutPanel()

	wipe(placed)

	-- 1) пробуем показать всех кандидатов
	local candidates = {}
	for _, name in ipairs(collected) do
		local frame = _G[name]
		if frame and not isForbiddenFrame(frame) then
			candidates[#candidates + 1] = frame
			if panel:IsShown() then
				frame:Show()
			else
				frame:Hide()
			end
		end
	end

	-- 2) LFT и подобные сами скрываются — не даём им держать пустой слот
	local i = 0
	for _, frame in ipairs(candidates) do
		if panel:IsShown() and not frame:IsShown() then
			-- аддон сам спрятал кнопку — пропускаем
			frame:SetParent(panel)
			frame:Hide()
		else
			i = i + 1
			placeButton(i, frame)
		end
	end

	if #collected > 0 then
		toggle:Show()
		setArrowTex()
		if not panel:IsShown() then
			hideAllPlaced()
		end
	else
		toggle:Hide()
		panel:Hide()
		hideAllPlaced()
	end
end



function M:SetupMinimapAddonButtons()
	FORBIDDEN_PARENTS[UIParent] = true
	FORBIDDEN_PARENTS[E.UIParent] = true
	if _G.ElvUIParent then FORBIDDEN_PARENTS[_G.ElvUIParent] = true end
	if _G.WorldFrame then FORBIDDEN_PARENTS[_G.WorldFrame] = true end
	if Minimap then FORBIDDEN_PARENTS[Minimap] = true end
	if M.MapHolder then FORBIDDEN_PARENTS[M.MapHolder] = true end
	if _G.MinimapCluster then FORBIDDEN_PARENTS[_G.MinimapCluster] = true end

	if panel then
		M:ProcessMinimapAddonButtons()
		return
	end

	panel = CreateFrame('Frame', 'RavenMMButtons', UIParent)
	panel:SetFrameStrata('MEDIUM')
	panel:SetFrameLevel(1)
	panel:SetTemplate('Transparent')
	if panel.backdrop then
		panel.backdrop:SetFrameLevel(0)
	end
	panel:Hide()
	panel:SetScript('OnShow', function()
		showAllPlaced()
		M:ProcessMinimapAddonButtons()
		setArrowTex()
	end)
	panel:SetScript('OnHide', function()
		hideAllPlaced()
		setArrowTex()
	end)

	toggle = CreateFrame('Button', 'RavenMMToggle', UIParent)
	toggle:SetSize(20, 14)
	toggle:SetTemplate(nil, true)
	toggle:SetFrameStrata('MEDIUM')
	toggle:SetFrameLevel(11)
	toggle:RegisterForClicks('LeftButtonUp')
	toggle:SetScript('OnClick', function()
		if panel:IsShown() then
			panel:Hide()
		else
			panel:Show()
		end
	end)
	toggle:SetScript('OnEnter', function(self)
		GameTooltip:SetOwner(self, 'ANCHOR_BOTTOM')
		GameTooltip:AddLine('Addon Buttons')
		GameTooltip:Show()
	end)
	toggle:SetScript('OnLeave', function() GameTooltip:Hide() end)

	local ticker = CreateFrame('Frame')
	ticker.elapsed = 0
	ticker:SetScript('OnUpdate', function(self, elapsed)
		self.elapsed = self.elapsed + elapsed
		if self.elapsed < 4 then return end
		self.elapsed = 0
		if db().enable then
			M:ProcessMinimapAddonButtons()
		end
	end)

	ticker:RegisterEvent('PLAYER_REGEN_DISABLED')
	ticker:SetScript('OnEvent', function()
		if db().hideInCombat and panel:IsShown() then
			panel:Hide()
		end
	end)

	M:ProcessMinimapAddonButtons()
	setArrowTex()
end

hooksecurefunc(M, 'Initialize', function()
	M:SetupMinimapAddonButtons()
end)

hooksecurefunc(M, 'UpdateSettings', function()
	if M.Initialized then
		M:ProcessMinimapAddonButtons()
		setArrowTex()
	end
end)

if M.Initialized then
	M:SetupMinimapAddonButtons()
end
