-- Raven: жёлтый тост прогресса квеста часто врёт (1/10), а лог/тултип верны (6/10).
-- Гейт — Questie: берём его currentQuestlog + C_QuestLog.GetQuestObjectives / leaderboard.

local E = unpack(ElvUI)
if type(E) ~= 'table' then return end

local QPF = E:NewModule('QuestProgressFix', 'AceEvent-3.0')

local hooked
local pending

local function questieImport(name)
	if type(_G.QuestieLoader) ~= 'table' or not _G.QuestieLoader.ImportModule then return nil end
	local ok, mod = pcall(_G.QuestieLoader.ImportModule, _G.QuestieLoader, name)
	if ok and type(mod) == 'table' then return mod end
	return nil
end

local function trim(s)
	if type(s) ~= 'string' then return '' end
	return (s:gsub('^%s+', ''):gsub('%s+$', ''))
end

local function parseProgress(msg)
	if type(msg) ~= 'string' then return end
	local name, a, b = msg:match('^(.+) slain: (%d+)/(%d+)$')
	if name then
		return trim(name), tonumber(a), tonumber(b), 'slain'
	end
	name, a, b = msg:match('^(.+): (%d+)/(%d+)$')
	if name then
		return trim(name), tonumber(a), tonumber(b), 'plain'
	end
end

local function namesMatch(a, b)
	a, b = trim(a or ''):lower(), trim(b or ''):lower()
	if a == '' or b == '' then return false end
	return a == b or a:find(b, 1, true) or b:find(a, 1, true)
end

local function objectiveNameFromText(text)
	if type(text) ~= 'string' then return '' end
	local n = text:match('^(.+) slain:') or text:match('^(.+):') or text
	return trim(n)
end

-- Живые цифры через Questie (список квестов) + C_QuestLog / leaderboard.
local function lookupCounts(objName, req)
	local QuestiePlayer = questieImport('QuestiePlayer')
	if not QuestiePlayer or type(QuestiePlayer.currentQuestlog) ~= 'table' then return end

	local bestFulfilled, bestRequired

	local function consider(fulfilled, required)
		fulfilled, required = tonumber(fulfilled), tonumber(required)
		if not fulfilled or not required or required <= 0 then return end
		if req and required ~= req then return end
		if not bestFulfilled or fulfilled > bestFulfilled then
			bestFulfilled, bestRequired = fulfilled, required
		end
	end

	for questId, quest in pairs(QuestiePlayer.currentQuestlog) do
		if type(questId) == 'number' then
			local objs
			if _G.C_QuestLog and type(_G.C_QuestLog.GetQuestObjectives) == 'function' then
				local ok, list = pcall(_G.C_QuestLog.GetQuestObjectives, questId)
				if ok then objs = list end
			end
			if type(objs) == 'table' then
				for _, obj in pairs(objs) do
					if type(obj) == 'table' then
						local n = objectiveNameFromText(obj.text) or obj.text
						if namesMatch(n, objName) then
							consider(obj.numFulfilled, obj.numRequired)
						end
					end
				end
			end
		end

		if type(quest) == 'table' and type(quest.Objectives) == 'table' then
			for _, obj in pairs(quest.Objectives) do
				if type(obj) == 'table' then
					local n = objectiveNameFromText(obj.Description) or obj.Description
					if namesMatch(n, objName) then
						consider(obj.Collected, obj.Needed)
					end
				end
			end
		end
	end

	-- запас: весь journal, если Questie ещё не успел отметить квест
	if not bestFulfilled and type(GetNumQuestLogEntries) == 'function' and type(GetQuestLogLeaderBoard) == 'function' then
		local okN, num = pcall(GetNumQuestLogEntries)
		if okN and num then
			for i = 1, num do
				local nObj = 0
				if type(GetNumQuestLeaderBoards) == 'function' then
					local ok, n = pcall(GetNumQuestLeaderBoards, i)
					if ok and type(n) == 'number' then nObj = n end
				end
				for o = 1, nObj do
					local t = { pcall(GetQuestLogLeaderBoard, o, i) }
					if t[1] and t[2] then
						local n = objectiveNameFromText(t[2])
						if namesMatch(n, objName) then
							-- text, type, finished, fulfilled, required
							consider(t[5], t[6])
							local c, r = tostring(t[2]):match('(%d+)/(%d+)')
							consider(c, r)
						end
					end
				end
			end
		end
	end

	return bestFulfilled, bestRequired
end

local function correctMessage(msg)
	local name, cur, req, kind = parseProgress(msg)
	if not name then return nil end
	local fulfilled, required = lookupCounts(name, req)
	if not fulfilled or not required then return nil end
	if fulfilled == cur and required == req then return nil end
	-- тост занижает (1 вместо 6) — не откатываем, если lookup вдруг отстаёт
	if fulfilled < cur then return nil end
	if kind == 'slain' then
		return string.format('%s slain: %d/%d', name, fulfilled, required)
	end
	return string.format('%s: %d/%d', name, fulfilled, required)
end

local function after(delay, fn)
	if _G.C_Timer and _G.C_Timer.After then
		_G.C_Timer.After(delay, fn)
		return
	end
	local f = CreateFrame('Frame')
	local t = 0
	f:SetScript('OnUpdate', function(self, elapsed)
		t = t + elapsed
		if t >= delay then
			self:SetScript('OnUpdate', nil)
			fn()
		end
	end)
end

local function hookErrorsFrame()
	if hooked then return end
	local frame = _G.UIErrorsFrame
	if not frame or type(frame.AddMessage) ~= 'function' then return end
	hooked = true
	local orig = frame.AddMessage
	frame.AddMessage = function(self, msg, r, g, b, id, holdTime, ...)
		local name = parseProgress(msg)
		if not name then
			return orig(self, msg, r, g, b, id, holdTime, ...)
		end
		-- без Questie не трогаем
		if not questieImport('QuestiePlayer') then
			return orig(self, msg, r, g, b, id, holdTime, ...)
		end

		-- тост приходит раньше обновления лога: короткая задержка, потом верные цифры
		local rr, gg, bb, iid, ht = r, g, b, id, holdTime
		local original = msg
		pending = original
		after(0.12, function()
			if pending ~= original then return end
			pending = nil
			local fixed = correctMessage(original)
			orig(self, fixed or original, rr, gg, bb, iid, ht)
		end)
		-- исходный неверный тост глушим
	end
end

function QPF:Initialize()
	local function tryHook()
		if questieImport('QuestiePlayer') then
			hookErrorsFrame()
		end
	end
	tryHook()
	local f = CreateFrame('Frame')
	f:RegisterEvent('PLAYER_LOGIN')
	f:RegisterEvent('ADDON_LOADED')
	f:SetScript('OnEvent', function(_, event, addon)
		if event == 'PLAYER_LOGIN' or addon == 'Questie' then
			tryHook()
		end
	end)
end

E:RegisterModule(QPF:GetName())
