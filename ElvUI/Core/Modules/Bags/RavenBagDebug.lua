-- RavenBagDebug :: полная отладка сумок (бой / после боя / freeze / хуки).
-- Лог: Logs\bag-debug.txt (RavenEraGate AppendFile).
-- /bagdebug on|off|status|clear|dump
-- По умолчанию ВКЛ после LOGIN на время отлова (off через /bagdebug off).

local E = unpack(ElvUI)
local B = E:GetModule('Bags')

local OUT = 'Logs\\bag-debug.txt'
local SEP = string.char(1)
local DLL_FILE_DEBUG = false -- release: no DLL / chat bag debug
local ON = false
local seq = 0
local lastFlush = 0
local buf = {}

local function gateWrite(mode, text)
	if not DLL_FILE_DEBUG then return false end
	if type(RavenEraGate) ~= 'function' then return false end
	return pcall(RavenEraGate, mode, OUT .. SEP .. text)
end

local function flush(force)
	if not DLL_FILE_DEBUG or #buf == 0 then
		wipe(buf)
		return
	end
	local now = GetTime and GetTime() or 0
	if not force and (now - lastFlush) < 0.25 and #buf < 40 then return end
	local chunk = table.concat(buf, '\n') .. '\n'
	wipe(buf)
	lastFlush = now
	gateWrite('AppendFile', chunk)
end

local function log(kind, msg)
	if not DLL_FILE_DEBUG or not ON then return end
	seq = seq + 1
	local t = GetTime and GetTime() or 0
	local combat = (InCombatLockdown and InCombatLockdown()) and 1 or 0
	local line = string.format(
		'%06d t=%.3f combat=%d %s %s',
		seq, t, combat, tostring(kind), tostring(msg or '')
	)
	buf[#buf + 1] = line
	flush(false)
end

local function shortStack(levels)
	if type(debugstack) ~= 'function' then return '' end
	local s = debugstack(3, levels or 5, 0) or ''
	s = s:gsub('[\r\n]+', ' | '):gsub('%s+', ' ')
	if #s > 220 then s = s:sub(1, 220) .. '…' end
	return s
end

local function virtSnap()
	local H = B.RavenVirtual_TestHooks
	if not H then return 'virt=nil' end
	local conf = H.conf and H.conf()
	local en = conf and conf.enable
	local fu = H.freezeUntil and H.freezeUntil() or {}
	local now = GetTime()
	local ps = H.pickupScope and H.pickupScope()
	return string.format(
		'virt=%s freezeBags=%.2f freezeBank=%.2f pickup=%s',
		tostring(en and true or false),
		math.max(0, (fu.bags or 0) - now),
		math.max(0, (fu.bank or 0) - now),
		tostring(ps)
	)
end

local function bagSnap()
	local bf = B.BagFrame
	local bk = B.BankFrame
	return string.format(
		'bagFrame=%s bankFrame=%s %s',
		tostring(bf and bf:IsShown()),
		tostring(bk and bk:IsShown()),
		virtSnap()
	)
end

local function countPendingSecure()
	local n = 0
	if not (B.BagFrame and B.BagFrame.Bags) then return 0 end
	-- best-effort: scan bag slots for _ravenUseSecurePending
	for _, bagFrame in pairs(B.BagFrame.Bags) do
		if type(bagFrame) == 'table' then
			for _, slot in pairs(bagFrame) do
				if type(slot) == 'table' and slot._ravenUseSecurePending then
					n = n + 1
				end
			end
		end
	end
	return n
end

-- ----- event frame -----
local f = CreateFrame('Frame')
local EVENTS = {
	'PLAYER_LOGIN',
	'PLAYER_ENTERING_WORLD',
	'PLAYER_REGEN_DISABLED',
	'PLAYER_REGEN_ENABLED',
	'BAG_UPDATE',
	'ITEM_LOCK_CHANGED',
	'BAG_UPDATE_DELAYED',
	'PLAYERBANKSLOTS_CHANGED',
	'BANKFRAME_OPENED',
	'BANKFRAME_CLOSED',
	'MAIL_SHOW',
	'MAIL_CLOSED',
	'MERCHANT_SHOW',
	'MERCHANT_CLOSED',
	'TRADE_SHOW',
	'TRADE_CLOSED',
	'CURSOR_UPDATE',
	'ADDON_ACTION_BLOCKED',
	'ADDON_ACTION_FORBIDDEN',
	'UI_ERROR_MESSAGE',
	'UI_INFO_MESSAGE',
}

for _, ev in ipairs(EVENTS) do
	pcall(f.RegisterEvent, f, ev)
end

f:SetScript('OnEvent', function(_, event, a1, a2, a3, a4)
	if event == 'PLAYER_LOGIN' then
		if not DLL_FILE_DEBUG then return end
		gateWrite('ExportFile', '') -- truncate
		log('BOOT', 'BagDebug ON ' .. bagSnap())
		E:Print('|cffff9933BagDebug|r: log → Logs\\bag-debug.txt  (/bagdebug off)')
		return
	end
	if not DLL_FILE_DEBUG or not ON then return end

	if event == 'PLAYER_REGEN_DISABLED' then
		log('COMBAT+', bagSnap() .. ' pendingSecure=' .. tostring(countPendingSecure()))
		return
	end
	if event == 'PLAYER_REGEN_ENABLED' then
		log('COMBAT-', bagSnap() .. ' pendingSecure=' .. tostring(countPendingSecure())
			.. ' layoutPend=' .. tostring(B._ravenLayoutPending)
			.. ' openPend=' .. tostring(B._ravenOpenBagsPending)
			.. ' viewPend=' .. tostring(B._ravenViewPending)
			.. ' firstOpenPend=' .. tostring(B._ravenFirstOpenPending))
		C_Timer.After(0.05, function()
			log('COMBAT-flush', bagSnap() .. ' pendingSecure=' .. tostring(countPendingSecure()))
			flush(true)
		end)
		return
	end
	if event == 'BAG_UPDATE' or event == 'BAG_UPDATE_DELAYED' then
		log(event, 'bagID=' .. tostring(a1) .. ' ' .. bagSnap())
		return
	end
	if event == 'ITEM_LOCK_CHANGED' then
		log('LOCK', string.format('bag=%s slot=%s %s', tostring(a1), tostring(a2), bagSnap()))
		return
	end
	if event == 'ADDON_ACTION_BLOCKED' or event == 'ADDON_ACTION_FORBIDDEN' then
		log(event, string.format('addon=%s func=%s stack=%s', tostring(a1), tostring(a2), shortStack(8)))
		flush(true)
		return
	end
	if event == 'UI_ERROR_MESSAGE' or event == 'UI_INFO_MESSAGE' then
		local msg = tostring(a2 or a1 or '')
		local low = msg:lower()
		if low:find('bag', 1, true) or low:find('item', 1, true) or low:find('inventory', 1, true)
			or low:find('mail', 1, true) or low:find('attach', 1, true) or low:find('locked', 1, true)
			or low:find('equip', 1, true) or low:find('combat', 1, true) then
			log(event, msg)
		end
		return
	end
	if event == 'CURSOR_UPDATE' then
		local has = CursorHasItem and CursorHasItem()
		local info = has and GetCursorInfo and { GetCursorInfo() } or nil
		log('CURSOR', string.format('has=%s info=%s %s', tostring(has), info and table.concat(info, ',') or '-', bagSnap()))
		return
	end
	log(event, string.format('%s %s %s %s | %s', tostring(a1), tostring(a2), tostring(a3), tostring(a4), bagSnap()))
end)

-- НЕ оборачиваем UseContainerItem/PickupContainerItem: подмена global →
-- ADDON_ACTION_FORBIDDEN из SecureCmdUseItem / кликов по сумкам (уже поймано в логе).

-- Bag frame show/hide
local function hookFrames()
	if _G.RavenBagDebugFrameHooked then return end
	_G.RavenBagDebugFrameHooked = true
	local function hook(frame, tag)
		if not frame or frame._ravenDbgHook then return end
		frame._ravenDbgHook = true
		frame:HookScript('OnShow', function() log(tag .. '_SHOW', bagSnap()) end)
		frame:HookScript('OnHide', function() log(tag .. '_HIDE', bagSnap()) end)
	end
	C_Timer.After(1, function()
		hook(B.BagFrame, 'BagFrame')
		hook(B.BankFrame, 'BankFrame')
		log('HOOKS', 'installed (events-only, no API wraps) ' .. bagSnap())
		flush(true)
	end)
end

-- Virtual bag: freeze/thaw probes via ticker while ON
local tick = CreateFrame('Frame')
tick.acc = 0
tick.prevFreeze = { bags = 0, bank = 0 }
tick:SetScript('OnUpdate', function(self, elapsed)
	if not ON then return end
	self.acc = self.acc + (elapsed or 0)
	if self.acc < 0.5 then return end
	self.acc = 0
	local H = B.RavenVirtual_TestHooks
	if not H or not H.freezeUntil then return end
	local fu = H.freezeUntil() or {}
	local now = GetTime()
	for _, sc in ipairs({ 'bags', 'bank' }) do
		local left = math.max(0, (fu[sc] or 0) - now)
		local prev = self.prevFreeze[sc] or 0
		if prev <= 0 and left > 0 then
			log('FREEZE+', sc .. ' left=' .. string.format('%.2f', left) .. ' ' .. bagSnap())
		elseif prev > 0 and left <= 0 then
			log('FREEZE-', sc .. ' ' .. bagSnap())
			flush(true)
		end
		self.prevFreeze[sc] = left
	end
end)

hookFrames()

-- ----- slash -----
SLASH_BAGDEBUG1 = '/bagdebug'
SlashCmdList.BAGDEBUG = function(msg)
	if not DLL_FILE_DEBUG then
		E:Print('BagDebug: disabled in this build')
		return
	end
	msg = strlower(strtrim(msg or ''))
	if msg == 'off' or msg == '0' then
		ON = false
		flush(true)
		E:Print('BagDebug: OFF')
	elseif msg == 'on' or msg == '1' or msg == '' then
		ON = true
		gateWrite('AppendFile', '\n--- resume ' .. date('%H:%M:%S') .. ' ---\n')
		log('RESUME', bagSnap())
		flush(true)
		E:Print('BagDebug: ON → Logs\\bag-debug.txt')
	elseif msg == 'clear' then
		gateWrite('ExportFile', '')
		seq = 0
		E:Print('BagDebug: log cleared')
	elseif msg == 'dump' or msg == 'status' then
		log('DUMP', bagSnap() .. ' pendingSecure=' .. tostring(countPendingSecure())
			.. ' mailWrap=' .. tostring(_G.RavenMailAttach24BagHooked)
			.. ' queueActive=' .. tostring(_G.RavenMailQueueActive))
		flush(true)
		E:Print('BagDebug: snapshot written')
	elseif msg == 'thaw' then
		local H = B.RavenVirtual_TestHooks
		if H and H.forceThaw then
			H.forceThaw('bags')
			H.forceThaw('bank')
			log('THAW_FORCE', bagSnap())
			flush(true)
			E:Print('BagDebug: force thaw bags+bank')
		else
			E:Print('BagDebug: no TestHooks')
		end
	else
		E:Print('/bagdebug on|off|status|clear|dump|thaw')
	end
end

B.RavenBagDebug = {
	log = log,
	flush = function() flush(true) end,
	isOn = function() return ON end,
}
