local E, L, V, P, G = unpack(ElvUI)
local M = E:GetModule('Minimap')

local _G = _G
local Minimap = _G.Minimap
local CreateFrame = CreateFrame
local GetNumTrackingTypes = GetNumTrackingTypes
local GetTrackingInfo = GetTrackingInfo
local SetTracking = SetTracking
local UIDropDownMenu_Initialize = UIDropDownMenu_Initialize
local ToggleDropDownMenu = ToggleDropDownMenu
local HideDropDownMenu = HideDropDownMenu
local UIDropDownMenu_CreateInfo = UIDropDownMenu_CreateInfo
local UIDropDownMenu_AddButton = UIDropDownMenu_AddButton

-- Полоска трекинга в TOPLEFT миникарты: иконка + текущий поиск, клик → выбор.

local bar, drop

local function isFindOrTrack(name)
	return name and (name:find('^Find ') or name:find('^Track ') or name:find('^Sense '))
end

local function getDisplayTracking()
	if not GetNumTrackingTypes then return nil, nil end
	local filterName, filterTex
	for i = 1, GetNumTrackingTypes() do
		local name, tex, active = GetTrackingInfo(i)
		if active and name then
			if isFindOrTrack(name) then
				return name, tex, i
			end
			if not filterName then
				filterName, filterTex = name, tex
			end
		end
	end
	return filterName, filterTex
end

local function clearFindOrTrack()
	if not GetNumTrackingTypes then return end
	for i = 1, GetNumTrackingTypes() do
		local name, _, active = GetTrackingInfo(i)
		if active and isFindOrTrack(name) then
			SetTracking(i, false)
		end
	end
end

local function shortName(name)
	if not name then return 'None' end
	name = name:gsub('^Find ', ''):gsub('^Track ', ''):gsub('^Sense ', '')
	return name
end

function M:UpdateTrackingBar()
	if not bar then return end
	local name, tex = getDisplayTracking()
	if tex then
		bar.icon:SetTexture(tex)
		bar.icon:SetTexCoord(unpack(E.TexCoords))
		bar.icon:Show()
	else
		bar.icon:SetTexture([[Interface\Minimap\Tracking\None]])
		bar.icon:Show()
	end
	bar.text:SetText(shortName(name))
	if name then
		bar.text:SetTextColor(1, 0.82, 0)
	else
		bar.text:SetTextColor(0.6, 0.6, 0.6)
	end
end

local function trackingDrop_Initialize(self, level)
	if not level then level = 1 end
	if not GetNumTrackingTypes then return end

	-- 1) Find / Track — только одно
	local hasFind = false
	for i = 1, GetNumTrackingTypes() do
		local n, _, a = GetTrackingInfo(i)
		if a and isFindOrTrack(n) then
			hasFind = true
			break
		end
	end

	local info = UIDropDownMenu_CreateInfo()
	info.text = 'None'
	info.checked = not hasFind
	info.isNotRadio = false
	info.func = function()
		clearFindOrTrack()
		M:UpdateTrackingBar()
		HideDropDownMenu(1)
	end
	UIDropDownMenu_AddButton(info, level)

	for i = 1, GetNumTrackingTypes() do
		local name, tex, active = GetTrackingInfo(i)
		if isFindOrTrack(name) then
			info = UIDropDownMenu_CreateInfo()
			info.text = name
			info.icon = tex
			info.checked = active and true or false
			info.isNotRadio = false
			info.keepShownOnClick = false
			info.arg1 = i
			info.func = function(_, index)
				local _, _, wasActive = GetTrackingInfo(index)
				clearFindOrTrack()
				if not wasActive then
					SetTracking(index, true)
				end
				M:UpdateTrackingBar()
				HideDropDownMenu(1)
			end
			UIDropDownMenu_AddButton(info, level)
		end
	end

	-- 2) Фильтры карты: Инн, Почта, Ремонт… — включаются по отдельности
	info = UIDropDownMenu_CreateInfo()
	info.text = 'Filters'
	info.isTitle = true
	info.notCheckable = true
	UIDropDownMenu_AddButton(info, level)

	for i = 1, GetNumTrackingTypes() do
		local name, tex, active = GetTrackingInfo(i)
		if name and not isFindOrTrack(name) then
			info = UIDropDownMenu_CreateInfo()
			info.text = name
			info.icon = tex
			info.checked = active and true or false
			info.isNotRadio = true -- квадратный чекбокс
			info.keepShownOnClick = true
			info.arg1 = i
			info.func = function(_, index)
				local _, _, isActive = GetTrackingInfo(index)
				SetTracking(index, not isActive)
				M:UpdateTrackingBar()
			end
			UIDropDownMenu_AddButton(info, level)
		end
	end
end

local function isOurMenuOpen()
	local list = _G.DropDownList1
	if not (list and list:IsShown()) then return false end
	-- открыт именно наш дропдаун
	return list.dropdown == drop or UIDROPDOWNMENU_OPEN_MENU == drop
end

local function toggleMenu()
	if not drop then return end
	if isOurMenuOpen() then
		HideDropDownMenu(1)
		return
	end
	ToggleDropDownMenu(1, nil, drop, bar, 0, 0)
end

function M:SetupTrackingBar()
	if bar then
		M:UpdateTrackingBar()
		return
	end

	bar = CreateFrame('Button', 'RavenMinimapTrackingBar', Minimap)
	bar:SetSize(110, 18)
	bar:SetPoint('TOPLEFT', Minimap, 'TOPLEFT', 2, -2)
	bar:SetFrameStrata(Minimap:GetFrameStrata() or 'LOW')
	bar:SetFrameLevel((Minimap:GetFrameLevel() or 1) + 20)
	bar:SetTemplate('Transparent')
	bar:RegisterForClicks('LeftButtonUp', 'RightButtonUp')
	bar:EnableMouse(true)

	bar.icon = bar:CreateTexture(nil, 'ARTWORK')
	bar.icon:SetSize(14, 14)
	bar.icon:SetPoint('LEFT', 2, 0)

	bar.text = bar:CreateFontString(nil, 'OVERLAY')
	bar.text:FontTemplate(nil, 11, 'OUTLINE')
	bar.text:SetPoint('LEFT', bar.icon, 'RIGHT', 3, 0)
	bar.text:SetPoint('RIGHT', bar, 'RIGHT', -4, 0)
	bar.text:SetJustifyH('LEFT')
	bar.text:SetWordWrap(false)

	bar.arrow = bar:CreateTexture(nil, 'ARTWORK')
	bar.arrow:SetSize(8, 8)
	bar.arrow:SetPoint('RIGHT', -3, 0)
	local arrowTex = E.Media.Textures.ArrowUp
	if arrowTex then
		bar.arrow:SetTexture(arrowTex)
		bar.arrow:SetTexCoord(0, 1, 1, 0) -- вниз
		bar.arrow:SetVertexColor(0.9, 0.9, 0.9)
	end
	-- текст не залезает на стрелку
	bar.text:SetPoint('RIGHT', bar.arrow, 'LEFT', -2, 0)

	bar:SetScript('OnClick', function()
		toggleMenu()
	end)
	bar:SetScript('OnEnter', function(self)
		GameTooltip:SetOwner(self, 'ANCHOR_BOTTOMLEFT')
		GameTooltip:AddLine('Tracking')
		local name = getDisplayTracking()
		if name then
			GameTooltip:AddLine(name, 1, 1, 1)
		else
			GameTooltip:AddLine('None', 0.6, 0.6, 0.6)
		end
		GameTooltip:AddLine('Click to change', 0.2, 1, 0.2)
		GameTooltip:Show()
	end)
	bar:SetScript('OnLeave', function() GameTooltip:Hide() end)

	drop = CreateFrame('Frame', 'RavenMinimapTrackingDropDown', E.UIParent, 'UIDropDownMenuTemplate')
	drop:SetID(1)
	drop:Hide()
	-- свой список (надёжнее MiniMapTrackingDropDown на Raven)
	UIDropDownMenu_Initialize(drop, trackingDrop_Initialize, 'MENU')
	drop.noResize = true

	local f = CreateFrame('Frame')
	f:RegisterEvent('MINIMAP_UPDATE_TRACKING')
	f:RegisterEvent('PLAYER_ENTERING_WORLD')
	f:SetScript('OnEvent', function()
		M:UpdateTrackingBar()
	end)

	-- прячем стандартную кнопку трекинга — заменяем полоской
	local tracking = _G.MiniMapTrackingFrame or _G.MiniMapTracking
	if tracking then
		tracking:SetParent(E.HiddenFrame)
	end

	M:UpdateTrackingBar()
end

hooksecurefunc(M, 'Initialize', function()
	M:SetupTrackingBar()
end)

hooksecurefunc(M, 'UpdateSettings', function()
	if bar then
		bar:ClearAllPoints()
		bar:SetPoint('TOPLEFT', Minimap, 'TOPLEFT', 2, -2)
		M:UpdateTrackingBar()
	elseif M.Initialized then
		M:SetupTrackingBar()
	end
end)

hooksecurefunc(M, 'HandleTrackingButton', function()
	-- не даём ElvUI вернуть стандартный tracking поверх нашей полоски
	local tracking = _G.MiniMapTrackingFrame or _G.MiniMapTracking
	if tracking and bar then
		tracking:SetParent(E.HiddenFrame)
	end
end)

if M.Initialized then
	M:SetupTrackingBar()
end
