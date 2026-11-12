-- ShotCast :: показывает ranged-выстрелы в штатном кастбаре ElvUI.
--
-- Клиент 1.14 не присылает UNIT_SPELLCAST_START для Steady Shot / Auto Shot
-- (только SUCCEEDED), поэтому oUF-кастбар их не видит. Ловим CLEU
-- SPELL_CAST_START игрока и вручную запускаем ElvUF_Player.Castbar в режиме
-- empowering: oUF в нём не прячет полосу, когда UnitCastingInfo("player") пуст.
--
-- /shotcast — вкл/выкл

local E = unpack(ElvUI)
if type(E) ~= 'table' then return end

local GetTime = GetTime
local UnitGUID = UnitGUID
local GetSpellInfo = GetSpellInfo
local UnitCastingInfo = UnitCastingInfo
local UnitChannelInfo = UnitChannelInfo

local DEFAULTS = { enabled = true }

local function db()
	E.db.shotcast = E.db.shotcast or {}
	local d = E.db.shotcast
	for k, v in pairs(DEFAULTS) do
		if d[k] == nil then d[k] = v end
	end
	return d
end

local playerGUID = UnitGUID('player')
local activeSpell = nil

local function castbar()
	local frame = _G.ElvUF_Player
	return frame and frame.Castbar
end

local function stop()
	activeSpell = nil
	local cb = castbar()
	if not cb then return end
	cb.casting, cb.channeling, cb.empowering = nil, nil, nil
	cb.duration = 0
	cb:Hide()
end

local function startFake(spellID, name, texture, castTime)
	local cb = castbar()
	if not cb then return end

	local dur = (tonumber(castTime) or 0) / 1000
	if dur <= 0 then return end

	activeSpell = spellID
	cb.casting, cb.channeling, cb.empowering = nil, nil, true
	-- oUF OnUpdateStage ждёт число стадий; без него 'for' limit error каждый кадр.
	cb.numStages = 0
	cb.curStage = 0
	cb.stagePoints = cb.stagePoints or {}
	cb.max = dur
	cb.duration = 0
	cb.startTime = GetTime()
	cb.delay = 0
	cb.holdTime = 0
	cb.spellID = spellID
	cb.spellName = name
	cb.notInterruptible = false

	cb:SetMinMaxValues(0, dur)
	cb:SetValue(0)
	if cb.Icon and texture then cb.Icon:SetTexture(texture) end
	if cb.Text then cb.Text:SetText(name or '') end
	if cb.Time then cb.Time:SetText('') end
	if cb.Spark then cb.Spark:Show() end
	cb:Show()
end

local cleu = CreateFrame('Frame')
cleu:RegisterEvent('COMBAT_LOG_EVENT_UNFILTERED')
cleu:SetScript('OnEvent', function()
	if not db().enabled then return end
	local t = { CombatLogGetCurrentEventInfo() }
	local sub, src, spellID, spellName = t[2], t[4], t[12], t[13]
	if src ~= playerGUID then return end

	if sub == 'SPELL_CAST_START' then
		local name, _, icon, castTime = GetSpellInfo(spellID)
		-- Только Steady Shot: Auto Shot не нужен (его показывает свинг-таймер).
		if not name or not name:find('Steady Shot', 1, true) then return end
		if not castTime or castTime <= 0 then return end
		-- Если клиент всё-таки дал обычный каст — отдаём его стандартному кастбару.
		C_Timer.After(0.05, function()
			if UnitCastingInfo and (UnitCastingInfo('player') or (UnitChannelInfo and UnitChannelInfo('player'))) then
				return
			end
			startFake(spellID, name or spellName, icon, castTime)
		end)
	elseif sub == 'SPELL_CAST_SUCCESS' or sub == 'SPELL_CAST_FAILED' then
		if not activeSpell or spellID == activeSpell then stop() end
	end
end)

local unitEvents = CreateFrame('Frame')
unitEvents:RegisterEvent('UNIT_SPELLCAST_INTERRUPTED')
unitEvents:RegisterEvent('UNIT_SPELLCAST_SUCCEEDED')
unitEvents:RegisterEvent('PLAYER_ENTERING_WORLD')
unitEvents:SetScript('OnEvent', function(_, event, unit, _, spellID)
	if event == 'PLAYER_ENTERING_WORLD' then
		playerGUID = UnitGUID('player')
		return
	end
	if unit ~= 'player' or not activeSpell then return end
	if not spellID or spellID == activeSpell then stop() end
end)

SLASH_SHOTCAST1 = '/shotcast'
SlashCmdList['SHOTCAST'] = function()
	local d = db()
	d.enabled = not d.enabled
	if not d.enabled then stop() end
	E:Print('ShotCast: ' .. (d.enabled and 'on' or 'off'))
end


