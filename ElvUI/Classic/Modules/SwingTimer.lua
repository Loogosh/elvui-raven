-- SwingTimer :: полосы таймера следующего авто-удара (модуль ElvUI, 1.14.2)
--
-- MH: CLEU SWING_DAMAGE/SWING_MISSED игрока, скорость — UnitAttackSpeed.
-- OH: те же события с isOffHand=true; интервал измеряется по времени между
--     ударами оффхенда (в 1.14 нет API скорости оффхенда), первый — как MH.
-- Ranged: RANGE_DAMAGE/RANGE_MISSED (Auto Shot), скорость — UnitRangedDamage.
--
-- Полосы крепятся к фрейму игрока: MH сверху, OH сразу под ней.
-- Настройки: ElvUI → Swing Timer; двигать — «Показать фиксаторы» → «Swing Timer».
-- Отладка: /swingtimer debug → Logs\SwingTimerDebug.txt

local E = unpack(ElvUI)
if type(E) ~= 'table' then return end

local ST = E:NewModule('SwingTimer')

local GetTime = GetTime
local UnitAttackSpeed = UnitAttackSpeed
local UnitRangedDamage = UnitRangedDamage
local UnitGUID = UnitGUID
local unpack = unpack

local DEFAULTS = {
	enabled = true,
	showOH = true,
	width = 180,
	height = 12,
	fontSize = 10,
	color = { 1.0, 0.62, 0.1 },
	colorOH = { 0.35, 0.75, 1.0 },
	xOffset = 0,
	yOffset = -6,
	debug = false,
}

local function db()
	E.db.swingtimer = E.db.swingtimer or {}
	local d = E.db.swingtimer
	for k, v in pairs(DEFAULTS) do
		if d[k] == nil then
			if type(v) == 'table' then
				local copy = {}
				for kk, vv in pairs(v) do copy[kk] = vv end
				d[k] = copy
			else
				d[k] = v
			end
		end
	end
	return d
end

local mh, oh, textMH, textOH
local moverCreated = false
local mhDuration, mhStart = 1, 0
local ohDuration, ohStart = 1, 0
local lastOH
local lastMH
local autoAttacking = false
local autoRepeat = false
local playerGUID = UnitGUID('player')

local function rangedSpeed()
	local speed = UnitRangedDamage and select(1, UnitRangedDamage('player'))
	if speed and speed > 0 then return speed end
	local _, ranged = UnitAttackSpeed('player')
	return (ranged and ranged > 0) and ranged or 1
end

local function meleeSpeed()
	local main = UnitAttackSpeed('player')
	return (main and main > 0) and main or 1
end

local function anchorFrame()
	return _G.ElvUF_Player or _G.ElvUF_Target
end

local function makeBar(name, color)
	local f = CreateFrame('StatusBar', name, E.UIParent)
	f:Hide()
	f:SetMinMaxValues(0, 1)
	f:SetValue(0)
	f:SetStatusBarTexture(E.media.normTex)
	f:CreateBackdrop('Transparent')
	f:SetStatusBarColor(unpack(color))
	local t = f:CreateFontString(nil, 'OVERLAY')
	t:SetPoint('CENTER')
	t:SetJustifyH('CENTER')
	return f, t
end

local function ensureMover()
	if moverCreated or not E.CreateMover or not mh then return end
	local anchor = anchorFrame()
	if not anchor then return end

	mh:ClearAllPoints()
	mh:SetPoint('BOTTOM', anchor, 'BOTTOM', db().xOffset, db().yOffset)

	local ok = pcall(function()
		E:CreateMover(mh, 'SwingTimerMover', 'Swing Timer', nil, nil, nil, 'ALL,GENERAL')
	end)
	if ok then moverCreated = true end
end

local function layout()
	if not mh then return end
	local d = db()
	mh:SetSize(d.width, d.height)
	oh:SetSize(d.width, d.height)
	textMH:SetFont(E.media.normFont, d.fontSize, 'OUTLINE')
	textOH:SetFont(E.media.normFont, d.fontSize, 'OUTLINE')
	mh:SetStatusBarColor(unpack(d.color))
	oh:SetStatusBarColor(unpack(d.colorOH))
	oh:SetShown(d.showOH)
	oh:ClearAllPoints()
	oh:SetPoint('TOP', mh, 'BOTTOM', 0, -2)

	if moverCreated then return end
	local anchor = anchorFrame()
	mh:ClearAllPoints()
	if anchor then
		mh:SetPoint('BOTTOM', anchor, 'BOTTOM', d.xOffset, d.yOffset)
	else
		mh:SetPoint('CENTER', E.UIParent, 'CENTER', d.xOffset, d.yOffset - 140)
	end
end

local function stopTimers()
	if mh then mh:Hide() end
	if oh then oh:Hide() end
	lastOH = nil
end

local function startMH(duration)
	if not db().enabled then return end
	mhDuration = (duration and duration > 0) and duration or (autoRepeat and rangedSpeed() or meleeSpeed())
	mhStart = GetTime()
	mh:SetMinMaxValues(0, mhDuration)
	mh:SetValue(mhDuration)
	mh:Show()
end

local function startOH()
	local d = db()
	if not d.enabled or not d.showOH then return end
	local now = GetTime()
	if lastOH and (now - lastOH) > 0.2 and (now - lastOH) < 4 then
		ohDuration = now - lastOH
	end
	lastOH = now
	ohStart = now
	oh:SetMinMaxValues(0, ohDuration)
	oh:SetValue(ohDuration)
	oh:Show()
end

local function updateBar(bar, text, duration, start, now)
	local left = duration - (now - start)
	if left <= 0 then
		bar:SetValue(0)
		text:SetFormattedText('0.0')
		return
	end
	bar:SetValue(left)
	text:SetFormattedText('%.1f', left)
end

local function update()
	local now = GetTime()
	if mh and mh:IsShown() then updateBar(mh, textMH, mhDuration, mhStart, now) end
	if oh and oh:IsShown() then updateBar(oh, textOH, ohDuration, ohStart, now) end
end

function ST:Initialize()
	local ok, err = pcall(ST.InitFrame, self)
	if not ok then E:Print('SwingTimer: init failed: ' .. tostring(err)) end
end

function ST:InitFrame()
	if mh then return end
	local d = db()

	mh, textMH = makeBar('ElvUI_SwingTimer', d.color)
	oh, textOH = makeBar('ElvUI_SwingTimerOH', d.colorOH)
	mh:SetScript('OnUpdate', update)

	self.frame = mh

	ohDuration = meleeSpeed()   -- до первого измеренного интервала OH

	local events = CreateFrame('Frame')
	events:RegisterEvent('COMBAT_LOG_EVENT_UNFILTERED')
	events:RegisterEvent('UNIT_ATTACK')
	events:RegisterEvent('START_AUTOREPEAT_SPELL')
	events:RegisterEvent('STOP_AUTOREPEAT_SPELL')
	events:RegisterEvent('PLAYER_ENTERING_WORLD')

	events:SetScript('OnEvent', function(_, event, arg1)
		if event == 'PLAYER_ENTERING_WORLD' then
			playerGUID = UnitGUID('player')
			ensureMover()
			layout()
			return
		end

		if event == 'COMBAT_LOG_EVENT_UNFILTERED' then
			local info = { CombatLogGetCurrentEventInfo() }
			local sub, srcGUID = info[2], info[4]
			if srcGUID ~= playerGUID then return end

			local isSwing = (sub == 'SWING_DAMAGE' or sub == 'SWING_MISSED')
			local isRanged = (sub == 'RANGE_DAMAGE' or sub == 'RANGE_MISSED') or (sub == 'SPELL_DAMAGE' and info[12] == 75)
			-- Только реальные удары двигают таймер: касты/проки (SPELL_CAST_*) не должны
			-- сбрасывать measured, иначе автоатака «клипается» после скила.
			if not (isSwing or isRanged) then return end

			local now = GetTime()
			local off = info[19]

			if db().debug then
				local main, ranged = UnitAttackSpeed('player')
				local sinceMH = lastMH and (now - lastMH) or nil
				local line = string.format('%.3f|%s|spell=%s|off=%s|main=%s|ranged=%s|sinceMH=%s|mhDur=%s|ohDur=%s|auto=%s',
					now, tostring(sub), tostring(info[12]), tostring(off), tostring(main), tostring(ranged),
					tostring(sinceMH), tostring(mhDuration), tostring(ohDuration), tostring(autoAttacking))
				-- release: DLL file debug disabled
			end

			autoAttacking = true

			if isSwing and off then
				startOH()
				return
			end

			local measured
			if lastMH and (now - lastMH) > 0.2 and (now - lastMH) < 5 then
				measured = now - lastMH
			end
			lastMH = now

			local base = isRanged and rangedSpeed() or meleeSpeed()
			-- Замер может «клипнуться» движением/кастом: берём его, только если он
			-- близок к паспортной скорости, иначе считаем по API.
			local low = isRanged and 0.9 or 0.8
			local high = isRanged and 1.1 or 1.2
			if measured and (measured < base * low or measured > base * high) then
				measured = nil
			end

			if isRanged then
				autoRepeat = true
				startMH(measured or base)
			else
				autoRepeat = false
				startMH(measured or base)
			end
			return
		end

		if event == 'UNIT_ATTACK' then
			if arg1 == 'player' then
				autoAttacking = UnitExists('target') and UnitCanAttack('player', 'target') and not UnitIsDead('target')
				if autoAttacking then
					lastMH = nil
					startMH(autoRepeat and rangedSpeed() or meleeSpeed())
				else
					stopTimers()
				end
			end
			return
		end

		if event == 'START_AUTOREPEAT_SPELL' then
			autoRepeat = true
			startMH(rangedSpeed())
		elseif event == 'STOP_AUTOREPEAT_SPELL' then
			autoRepeat = false
			stopTimers()
		end
	end)

	self.events = events
	ensureMover()
	layout()
end

function ST:Refresh()
	layout()
	if not db().enabled then stopTimers() end
end

E:RegisterModule('SwingTimer')

SLASH_SWINGTIMER1 = '/swingtimer'
SlashCmdList['SWINGTIMER'] = function(msg)
	msg = string.lower(msg or '')
	local d = db()
	if msg == 'reset' then
		local holder = E.CreatedMovers and E.CreatedMovers['SwingTimerMover']
		if holder and holder.mover then
			local anchor = anchorFrame()
			holder.mover:ClearAllPoints()
			if anchor then holder.mover:SetPoint('BOTTOM', anchor, 'BOTTOM', 0, -6) end
			E:SaveMoverPosition('SwingTimerMover')
		end
		d.xOffset, d.yOffset = 0, -6
		ST:Refresh()
	elseif msg == 'debug' then
		d.debug = not d.debug
		-- release: DLL file debug disabled
		E:Print('SwingTimer: debug ' .. (d.debug and 'on' or 'off'))
	else
		d.enabled = not d.enabled
		ST:Refresh()
		E:Print('SwingTimer: ' .. (d.enabled and 'on' or 'off'))
	end
end





