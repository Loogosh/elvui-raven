local E, L, V, P, G = unpack(ElvUI)
local S = E:GetModule('Skins')

local _G = _G
local unpack = unpack
local tonumber = tonumber
local next = next
local pairs = pairs
local hooksecurefunc = hooksecurefunc

-- Цвета строк тренера:
--   белый   — заголовок раздела (с +/-)
--   зелёный — хватает уровня и (первый ранг / без ранга / прошлый ранг изучен)
--   оранжевый — уровня хватает, но прошлый ранг не изучен
--   красный — уровня не хватает
--   серый  — уже изучено
local COL_WHITE = { 1, 1, 1 }
local COL_GREEN = { 0.1, 1.0, 0.1 }
local COL_ORANGE = { 1.0, 0.55, 0.0 }
local COL_RED = { 1.0, 0.25, 0.25 }
local COL_GREY = { 0.5, 0.5, 0.5 }

local function rankNumber(rank)
	if not rank or rank == '' then return 0 end
	return tonumber(rank:match('(%d+)')) or 0
end

-- Клиентский баг Raven/1.14: GetNumCrafts()=0 и cat=available, пока не открыт Beast Training.
-- Библиотека охотника живёт в CraftFrame; на пета не смотрим. Кэш — в E.global, по персонажу.
local craftKnownCache = {}

local function charCacheKey()
	local name = UnitName and UnitName('player') or '?'
	local realm = GetRealmName and GetRealmName() or '?'
	return name .. '-' .. realm
end

local function bindCraftKnownCache()
	if not E.global then return end
	E.global.ravenBeastTraining = E.global.ravenBeastTraining or {}
	local key = charCacheKey()
	local db = E.global.ravenBeastTraining[key]
	if not db then
		db = {}
		E.global.ravenBeastTraining[key] = db
	end
	for name, rn in pairs(craftKnownCache) do
		if not db[name] or rn > db[name] then
			db[name] = rn
		end
	end
	craftKnownCache = db
end

local function cacheConsider(name, r)
	if not name then return end
	local rn = (not r or r == '') and 999 or rankNumber(r)
	local prev = craftKnownCache[name]
	if not prev or rn > prev then
		craftKnownCache[name] = rn
	end
end

local function isBeastTrainingCraft()
	if not (GetNumCrafts and GetCraftInfo) then return false end
	local n = GetNumCrafts() or 0
	if n <= 0 then return false end
	local craftName = GetCraftName and GetCraftName()
	if craftName and (craftName:find('Beast') or craftName:find('Training') or craftName:find('Pet')) then
		return true
	end
	for c = 1, math.min(n, 8) do
		local nm = GetCraftInfo(c)
		if nm and (nm == 'Growl' or nm == 'Great Stamina' or nm == 'Natural Armor' or nm:find('Resistance')) then
			return true
		end
	end
	return false
end

local function refreshCraftKnownCache()
	if not isBeastTrainingCraft() then return false end
	bindCraftKnownCache()
	for c = 1, (GetNumCrafts() or 0) do
		local nm, r = GetCraftInfo(c)
		cacheConsider(nm, r)
	end
	return true
end

local function considerRank(maxR, r)
	local rn = rankNumber(r)
	if not r or r == '' then
		return maxR and ((maxR > 999) and maxR or 999) or 999
	end
	return maxR and ((rn > maxR) and rn or maxR) or rn
end

-- Книга игрока + библиотека Beast Training. Не книга пета.
-- Высший ранг покрывает младшие (Hawk 3 → Rank 1 серый).
local function maxKnownRank(name)
	if not name then return nil end
	local maxR
	if BOOKTYPE_SPELL and GetSpellName then
		local i = 1
		while true do
			local n, r = GetSpellName(i, BOOKTYPE_SPELL)
			if not n then break end
			if n == name then maxR = considerRank(maxR, r) end
			i = i + 1
		end
	end
	if isBeastTrainingCraft() then
		for c = 1, (GetNumCrafts() or 0) do
			local n, r = GetCraftInfo(c)
			if n == name then maxR = considerRank(maxR, r) end
		end
	end
	local cached = craftKnownCache[name]
	if cached then
		maxR = maxR and ((cached > maxR) and cached or maxR) or cached
	end
	return maxR
end

local function isAbilityRankKnown(name, rank)
	local have = maxKnownRank(name)
	if have == nil then return false end
	local need = rankNumber(rank)
	if need <= 0 then return true end
	return have >= need
end

local function isPreviousRankKnown(name, rank)
	local rn = rankNumber(rank)
	if rn <= 1 then return true end
	local have = maxKnownRank(name)
	if have == nil then return false end
	return have >= (rn - 1)
end

local function trainerServiceColor(serviceIndex)
	if not GetTrainerServiceInfo then return nil end
	local name, rank, category = GetTrainerServiceInfo(serviceIndex)
	if not name then return nil end
	if category == 'header' then return COL_WHITE end

	-- Raven часто оставляет cat=available даже для уже выученного.
	if category == 'used' or isAbilityRankKnown(name, rank) then
		return COL_GREY
	end

	local levelReq = GetTrainerServiceLevelReq and (GetTrainerServiceLevelReq(serviceIndex) or 0) or 0
	local playerLevel = UnitLevel('player') or 1
	if playerLevel < levelReq then
		return COL_RED
	end

	if isPreviousRankKnown(name, rank) then
		return COL_GREEN
	end
	return COL_ORANGE
end

local function skinTrainerRowIcon(button, category, isExpanded)
	if not button then return end
	if category == 'header' then
		button:SetNormalTexture(isExpanded and E.Media.Textures.MinusButton or E.Media.Textures.PlusButton)
		local normal = button:GetNormalTexture()
		if normal then
			normal:Show()
			normal:SetDesaturated(false)
			normal:Size(16)
			normal:ClearAllPoints()
			normal:Point('LEFT', 5, 0)
		end
	else
		button:SetNormalTexture(E.ClearTexture)
	end
end

-- Один раз за сессию: если кэш пуст и Craft закрыт — открыть Beast Training, чтобы клиент отдал список.
local didTryCraftSync = false
local function trySyncBeastTrainingLibrary()
	if didTryCraftSync then return end
	if next(craftKnownCache) then
		didTryCraftSync = true
		return
	end
	if refreshCraftKnownCache() then
		didTryCraftSync = true
		return
	end
	if InCombatLockdown and InCombatLockdown() then return end
	if not (BOOKTYPE_SPELL and GetSpellName and CastSpell) then return end

	local i = 1
	while true do
		local n = GetSpellName(i, BOOKTYPE_SPELL)
		if not n then break end
		if n == 'Beast Training' then
			didTryCraftSync = true
			CastSpell(i, BOOKTYPE_SPELL)
			return
		end
		i = i + 1
	end
end

local function recolorTrainerIfShown()
	if ClassTrainerFrame and ClassTrainerFrame:IsShown() and ClassTrainerFrame_Update then
		ClassTrainerFrame_Update()
	end
end

function S:Blizzard_TrainerUI()
	if not (E.private.skins.blizzard.enable and E.private.skins.blizzard.trainer) then return end

	bindCraftKnownCache()

	local ClassTrainerFrame = _G.ClassTrainerFrame
	S:HandleFrame(ClassTrainerFrame, true, nil, 11, -12, -32, 76)

	_G.ClassTrainerExpandButtonFrame:StripTextures()

	S:HandleDropDownBox(_G.ClassTrainerFrameFilterDropDown)
	_G.ClassTrainerFrameFilterDropDown:Point('TOPRIGHT', -40, -64)

	_G.ClassTrainerListScrollFrame:StripTextures()
	S:HandleScrollBar(_G.ClassTrainerListScrollFrameScrollBar)

	_G.ClassTrainerDetailScrollFrame:StripTextures()
	S:HandleScrollBar(_G.ClassTrainerDetailScrollFrameScrollBar)

	_G.ClassTrainerSkillIcon:StripTextures()

	_G.ClassTrainerCancelButton:Kill()

	_G.ClassTrainerMoneyFrame:ClearAllPoints()
	_G.ClassTrainerMoneyFrame:Point('BOTTOMLEFT', _G.ClassTrainerFrame, 'BOTTOMLEFT', 18, 82)

	S:HandleButton(_G.ClassTrainerTrainButton)
	_G.ClassTrainerTrainButton:Point('BOTTOMRIGHT', -36, 80)

	S:HandleCloseButton(_G.ClassTrainerFrameCloseButton, ClassTrainerFrame.backdrop)

	hooksecurefunc('ClassTrainer_SetSelection', function()
		local skillIcon = _G.ClassTrainerSkillIcon:GetNormalTexture()
		if skillIcon then
			skillIcon:SetInside()
			skillIcon:SetTexCoord(unpack(E.TexCoords))

			_G.ClassTrainerSkillIcon:SetTemplate()
		end
	end)

	for i = 1, _G.CLASS_TRAINER_SKILLS_DISPLAYED do
		local highlight = _G['ClassTrainerSkill'..i..'Highlight']
		highlight:SetTexture('')
		highlight.SetTexture = E.noop
	end

	ClassTrainerFrame:HookScript('OnShow', function()
		bindCraftKnownCache()
		trySyncBeastTrainingLibrary()
	end)

	hooksecurefunc('ClassTrainerFrame_Update', function()
		refreshCraftKnownCache()
		for i = 1, _G.CLASS_TRAINER_SKILLS_DISPLAYED do
			local button = _G['ClassTrainerSkill'..i]
			local text = _G['ClassTrainerSkill'..i..'Text']
			if button and button:IsShown() then
				local serviceIndex = button:GetID()
				local name, rank, category, isExpanded = GetTrainerServiceInfo(serviceIndex)
				skinTrainerRowIcon(button, category, isExpanded)

				if text then
					local color = trainerServiceColor(serviceIndex)
					if color then
						text:SetTextColor(color[1], color[2], color[3])
					elseif category == 'header' then
						text:SetTextColor(1, 1, 1)
					end
				end
			end
		end

		local collapse = _G.ClassTrainerCollapseAllButton
		if collapse then
			if collapse.collapsed then
				collapse:SetNormalTexture(E.Media.Textures.PlusButton)
			else
				collapse:SetNormalTexture(E.Media.Textures.MinusButton)
			end
			local nt = collapse:GetNormalTexture()
			if nt then
				nt:Size(15)
				nt:ClearAllPoints()
				nt:Point('LEFT', 3, 2)
			end
		end
	end)

	-- После Train — дописать в кэш (Raven не ставит cat=used).
	hooksecurefunc('ClassTrainerTrainButton_OnClick', function()
		local idx = GetTrainerSelectionIndex and GetTrainerSelectionIndex()
		if not idx then return end
		local name, rank = GetTrainerServiceInfo(idx)
		if name then
			bindCraftKnownCache()
			cacheConsider(name, rank)
			if ClassTrainerFrame_Update then ClassTrainerFrame_Update() end
		end
	end)

	_G.ClassTrainerCollapseAllButton:SetHighlightTexture(E.ClearTexture)
	_G.ClassTrainerCollapseAllButton.SetHighlightTexture = E.noop

	_G.ClassTrainerCollapseAllButton:SetDisabledTexture(E.Media.Textures.PlusButton)
	_G.ClassTrainerCollapseAllButton.SetDisabledTexture = E.noop
	_G.ClassTrainerCollapseAllButton:GetDisabledTexture():SetPoint('LEFT', 3, 2)
	_G.ClassTrainerCollapseAllButton:GetDisabledTexture():Size(15)
	_G.ClassTrainerCollapseAllButton:GetDisabledTexture():SetDesaturated(true)
end

-- Открыли Beast Training → обновить библиотеку и перекрасить ClassTrainer (не сам CraftFrame).
do
	local function onCraftLibraryUpdate()
		if refreshCraftKnownCache() then
			recolorTrainerIfShown()
		end
	end
	local function hookCraft()
		if _G.CraftFrame_Update and not S._ravenCraftKnownHook then
			hooksecurefunc('CraftFrame_Update', onCraftLibraryUpdate)
			S._ravenCraftKnownHook = true
		end
	end
	hookCraft()
	local f = CreateFrame('Frame')
	f:RegisterEvent('ADDON_LOADED')
	f:RegisterEvent('PLAYER_LOGIN')
	f:SetScript('OnEvent', function(_, event, arg1)
		if event == 'PLAYER_LOGIN' then
			bindCraftKnownCache()
		elseif arg1 == 'Blizzard_CraftUI' then
			hookCraft()
			onCraftLibraryUpdate()
		end
	end)
end

S:AddCallbackForAddon('Blizzard_TrainerUI')
