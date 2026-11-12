-- QuestLogShow :: кнопка «Show» в журнале заданий ElvUI.
--
-- Показывается только если установлен Questie. По клику открывает карту на
-- координатах задания: если квест не выполнен — цель, если выполнен — сдатчик.
-- Координаты берём из уже нарисованных иконок Questie (QuestieMap:GetFramesForQuest),
-- потому что своего POI у клиента 1.14 нет.

local E = unpack(ElvUI)
if type(E) ~= 'table' then return end

local BUTTON_NAME = 'ElvUI_QuestLogShowButton'

local function questieMap()
	if type(_G.QuestieLoader) == 'table' and _G.QuestieLoader.ImportModule then
		local ok, map = pcall(_G.QuestieLoader.ImportModule, _G.QuestieLoader, 'QuestieMap')
		if ok and type(map) == 'table' then return map end
	end
	return _G.QuestieMap
end

local function questieReady()
	local map = questieMap()
	return type(map) == 'table' and type(map.GetFramesForQuest) == 'function'
end

local function isCompleteQuest(questID, index)
	if type(_G.IsQuestComplete) == 'function' and questID then
		local ok, done = pcall(IsQuestComplete, questID)
		if ok and done then return true end
	end
	if index and type(GetQuestLogTitle) == 'function' then
		-- GetQuestLogTitle: title, level, tag, group, header, collapsed, isComplete, ...
		local ok, _, _, _, _, _, _, isComplete = pcall(GetQuestLogTitle, index)
		if ok and isComplete then return true end
	end
	return false
end

local function findTarget(questID, complete)
	local map = questieMap()
	if not map then return nil end
	local ok, frames = pcall(map.GetFramesForQuest, map, questID)
	if not ok or type(frames) ~= 'table' then return nil end

	local fallback
	for _, frame in pairs(frames) do
		if frame and frame.UiMapID and frame.x and frame.y then
			fallback = fallback or frame
			local icon = frame.data and frame.data.Icon
			local isComplete = type(icon) == 'string' and icon:find('complete', 1, true) ~= nil
			if isComplete == complete then
				return frame
			end
		end
	end
	return fallback
end

local function openAt(frame)
	if not frame then return false end
	local map = _G.WorldMapFrame
	if not map or not map.Show then return false end

	pcall(map.Show, map)
	if map.SetMapID then
		pcall(map.SetMapID, map, frame.UiMapID)
	end

	-- Поцентровать, если клиент умеет; иначе останется открытая зона с пинами Questie.
	pcall(function()
		local canvas = map.GetCanvas and map:GetCanvas()
		if canvas and frame.x and frame.y then
			local w, h = canvas:GetWidth(), canvas:GetHeight()
			if w and h and w > 0 and h > 0 then
				local x, y = frame.x / 100 * w, frame.y / 100 * h
				if map.SetScrollChildPosition then
					map:SetScrollChildPosition(canvas, x, y)
				elseif map.SetPlayerToMapPosition then
					map:SetPlayerToMapPosition(frame.UiMapID, frame.x / 100, frame.y / 100)
				end
			end
		end
	end)
	return true
end

local function showSelected()
	local questID = type(GetQuestID) == 'function' and GetQuestID() or nil
	local index = type(GetQuestLogSelection) == 'function' and GetQuestLogSelection() or nil

	if (not questID or questID == 0) and index then
		local ok, _, _, _, _, _, _, _, _, id = pcall(GetQuestLogTitle, index)
		if ok then questID = id end
	end
	if not questID or questID == 0 then
		E:Print('QuestLog: выберите задание в журнале.')
		return
	end

	local complete = isCompleteQuest(questID, index)
	local frame = findTarget(questID, complete)
	if not frame then
		E:Print('QuestLog: у Questie нет координат для этого задания (оно не отслеживается?).')
		return
	end
	if not openAt(frame) then
		E:Print('QuestLog: не удалось открыть карту.')
	end
end

local function ensureButton()
	if not questieReady() then return end -- только при установленном Questie
	local log = _G.QuestLogFrame
	if not log or _G[BUTTON_NAME] then return end

	local btn = CreateFrame('Button', BUTTON_NAME, log, 'UIPanelButtonTemplate')
	btn:SetSize(80, 22)
	btn:SetText('Show')
	-- рядом с кнопками внизу журнала
	local exitBtn = _G.QuestLogFrameExitButton
	local abandon = _G.QuestLogFrameAbandonButton
	if exitBtn then
		btn:SetPoint('RIGHT', exitBtn, 'LEFT', -4, 0)
	elseif abandon then
		-- В этом клиенте ExitButton нет: ставим Show над «Abandon Quest».
		btn:SetPoint('BOTTOMLEFT', abandon, 'TOPLEFT', 0, 6)
	else
		btn:SetPoint('BOTTOMLEFT', log, 'BOTTOMLEFT', 10, 40)
	end
	btn:Show()
	btn:SetFrameStrata('DIALOG')
	btn:SetScript('OnClick', showSelected)
	btn:SetScript('OnEnter', function(self)
		GameTooltip:SetOwner(self, 'ANCHOR_RIGHT')
		GameTooltip:AddLine('Show on map')
		GameTooltip:AddLine('Открыть карту: цель квеста, а если выполнен — сдатчик (Questie).', 1, 1, 1, true)
		GameTooltip:Show()
	end)
	btn:SetScript('OnLeave', function() GameTooltip:Hide() end)
end

local boot = CreateFrame('Frame')
boot:RegisterEvent('PLAYER_LOGIN')
boot:RegisterEvent('ADDON_LOADED')
boot:SetScript('OnEvent', function(_, event, addon)
	if event == 'PLAYER_LOGIN' then
		C_Timer.After(1, ensureButton)
		local log = _G.QuestLogFrame
		if log and log.HookScript then log:HookScript('OnShow', ensureButton) end
	elseif event == 'ADDON_LOADED' and (addon == 'Questie' or addon == 'ElvUI') then
		C_Timer.After(1, ensureButton)
	end
end)

SLASH_QUESTLOGSHOW1 = '/questshow'
SlashCmdList['QUESTLOGSHOW'] = showSelected



