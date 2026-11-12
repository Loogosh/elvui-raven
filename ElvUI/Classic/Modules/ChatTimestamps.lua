-- ChatTimestamps :: включает время в чате ElvUI (General, Log, Loot и остальные окна).
--
-- ElvUI рисует метку в CH:AddMessage по E.db.chat.timeStampFormat; по умолчанию
-- там 'NONE'. Ставим '%H:%M:%S ' (локальное время), если пользователь не выбрал
-- другой формат. Боевой лог Blizzard/ElvUI не трогаем: у него своя отрисовка.
--
-- /chattime        включить/выключить
-- /chattime hms    формат ЧЧ:ММ:СС
-- /chattime hm     формат ЧЧ:ММ

local E = unpack(ElvUI)
if type(E) ~= 'table' then return end

local DEFAULT = '%H:%M:%S '

local function setFormat(fmt)
	local db = E.db and E.db.chat
	if not db then return end
	db.timeStampFormat = fmt
	db.timeStampLocalTime = true
	E:Print('ChatTimestamps: ' .. (fmt == 'NONE' and 'off' or fmt))
end

local boot = CreateFrame('Frame')
boot:RegisterEvent('PLAYER_LOGIN')
boot:SetScript('OnEvent', function()
	local db = E.db and E.db.chat
	if not db then return end
	-- Не перебиваем осознанный выбор пользователя: включаем только если стоит NONE.
	if db.timeStampFormat == 'NONE' or db.timeStampFormat == nil then
		setFormat(DEFAULT)
	end

	-- Log (боевой лог) идёт мимо ElvUI-хука AddMessage: у него своя отрисовка.
	-- Включаем штатное время Blizzard для этого фрейма, если формат не выключен.
	local log = _G.ChatFrame2
	if log and log.SetTimeVisible and db.timeStampFormat ~= 'NONE' then
		pcall(log.SetTimeVisible, log, true)
	end
end)

SLASH_CHATTIME1 = '/chattime'
SlashCmdList['CHATTIME'] = function(msg)
	msg = string.lower(msg or '')
	if msg == 'off' then
		setFormat('NONE')
	elseif msg == 'hm' then
		setFormat('%H:%M ')
	else
		setFormat(DEFAULT)
	end
end

