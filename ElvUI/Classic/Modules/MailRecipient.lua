-- MailRecipient :: последний получатель письма остаётся в поле «Кому».
--
-- Blizzard очищает SendMailNameEditBox при каждом открытии; модуль возвращает
-- туда последнее имя. Для друзей/гильдии/сохранённого адресата гасит попап
-- «This character might be someone you don't know» (на Raven он всплывает
-- даже когда C_FriendList.IsFriend == true, если у друга class/area=Unknown).
--
-- /mailto            показать сохранённое имя
-- /mailto clear      забыть получателя

local E = unpack(ElvUI)
if type(E) ~= 'table' then return end

local strlower = strlower
local Ambiguate = Ambiguate

local function db()
	E.db.mailRecipient = E.db.mailRecipient or ''
	return E.db.mailRecipient
end

-- На 1.14 поле «Кому» — SendMailNameEditBox (SendMailFrameRecipientEditBox нет).
local function box()
	return _G.SendMailNameEditBox or _G.SendMailFrameRecipientEditBox
end

local function mailShown()
	local f = _G.SendMailFrame
	return f and f:IsShown()
end

local function normalize(text)
	if type(text) ~= 'string' then return '' end
	local linked = text:match('|Hplayer:([^:|]+)')
	if linked then text = linked end
	text = text:gsub('|c%x%x%x%x%x%x%x%x', ''):gsub('|r', '')
	text = text:match('^%s*(.-)%s*$') or text
	-- Name-Realm → Name. Also strip trailing "-" (Raven autocomplete / Ambiguate('mail')
	-- can leave "Pochtoprim-" → chat: No player named 'Pochtoprim-').
	text = text:gsub('%-+$', '')
	local name = text:match('^([^%-%s]+)%-%S+$')
	if name and name ~= '' then text = name end
	if Ambiguate then
		local ok, a = pcall(Ambiguate, text, 'none')
		if ok and type(a) == 'string' and a ~= '' then text = a end
	end
	text = text:gsub('%-+$', '')
	return text
end

local function sameName(a, b)
	a, b = normalize(a), normalize(b)
	if a == '' or b == '' then return false end
	return strlower(a) == strlower(b)
end

local function recipientName()
	local eb = box()
	return eb and normalize(eb:GetText()) or ''
end

local function isFriendName(name)
	name = normalize(name)
	if name == '' then return false end
	local CF = _G.C_FriendList
	-- Прямой IsFriend надёжнее обхода списка (Raven иногда отдаёт area=Unknown).
	if type(CF) == 'table' and type(CF.IsFriend) == 'function' then
		local ok, v = pcall(CF.IsFriend, name)
		if ok and v then return true end
	end
	if type(CF) == 'table' and type(CF.GetNumFriends) == 'function' and type(CF.GetFriendInfoByIndex) == 'function' then
		local n = CF.GetNumFriends() or 0
		for i = 1, n do
			local info = CF.GetFriendInfoByIndex(i)
			if type(info) == 'table' and sameName(info.name, name) then
				return true
			end
		end
	end
	if type(GetNumFriends) == 'function' and type(GetFriendInfo) == 'function' then
		for i = 1, GetNumFriends() or 0 do
			local n = GetFriendInfo(i)
			if sameName(n, name) then return true end
		end
	end
	return false
end

local function isGuildName(name)
	name = normalize(name)
	if name == '' then return false end
	if type(IsInGuild) == 'function' and not IsInGuild() then return false end
	if type(GetNumGuildMembers) ~= 'function' or type(GetGuildRosterInfo) ~= 'function' then return false end
	for i = 1, GetNumGuildMembers() or 0 do
		local n = GetGuildRosterInfo(i)
		if sameName(n, name) then return true end
	end
	return false
end

local function isKnownRecipient(name)
	name = normalize(name)
	if name == '' then return false end
	if sameName(name, db()) then return true end
	if isFriendName(name) then return true end
	if isGuildName(name) then return true end
	return false
end

local function fill()
	local eb = box()
	if not eb then return end
	local saved = normalize(db())
	if saved == '' then return end
	local text = eb:GetText()
	local clean = normalize(text)
	if not text or text == '' or text ~= clean then
		eb:SetText(saved)
	end
end

local function remember()
	local eb = box()
	if not eb then return end
	local text = normalize(eb:GetText())
	if text ~= '' and text ~= db() then
		E.db.mailRecipient = text
	end
end

local function isStrangerMailConfirmText(text)
	if type(text) ~= 'string' or text == '' then return false end
	local low = strlower(text)
	if low:find('might be someone', 1, true) then return true end
	if low:find("don't know", 1, true) and low:find('send', 1, true) then return true end
	if text:find('не знак', 1, true) then return true end
	if text:find('не знаком', 1, true) then return true end
	-- EN: "Really send NAME these items?"
	if low:find('really send', 1, true) and (low:find('these items', 1, true) or low:find('this item', 1, true) or low:find('following amount', 1, true)) then
		return true
	end
	return false
end

local function clickAccept(popup)
	if not popup then return end
	local btn = popup.button1 or _G[popup:GetName() .. 'Button1']
	if not btn or not btn.Click then return false end
	-- Raven/Blizzard держит Accept выключенным ~3 с (startDelay).
	if btn.Enable then btn:Enable() end
	if btn.SetEnabled then btn:SetEnabled(true) end
	btn:Click()
	return true
end

-- Ждём появления/разблокировки Accept до ~4 с, иначе ранний клик пустой.
local function clickAcceptWhenReady(popup)
	if not popup then return end
	local tries = { 0, 0.05, 0.15, 0.3, 0.5, 1.0, 1.5, 2.0, 2.5, 3.0, 3.5, 4.0 }
	local function attempt()
		if not popup:IsShown() then return end
		local text = popup.text and popup.text:GetText() or ''
		-- Пустой текст — ещё рано; не-confirm текст — стоп.
		if text ~= '' and not isStrangerMailConfirmText(text) then return end
		if text == '' then return end
		clickAccept(popup)
	end
	if C_Timer and C_Timer.After then
		for _, d in ipairs(tries) do
			if d == 0 then
				attempt()
			else
				C_Timer.After(d, attempt)
			end
		end
	else
		attempt()
	end
end

local function nameFromPopupText(text)
	if type(text) ~= 'string' then return '' end
	local n = text:match('[Rr]eally send%s+([%wА-Яа-яЁё]+)')
		or text:match('отправить%s+([%wА-Яа-яЁё]+)')
		or text:match('send%s+([%wА-Яа-яЁё]+)%s+these')
	return normalize(n or '')
end

local function isMailConfirmPopup(popup)
	if not popup then return false end
	local which = popup.which
	-- Только mail-confirm. ABANDON_QUEST / DELETE_ITEM / прочее — никогда.
	if which == 'ABANDON_QUEST' or which == 'ABANDON_QUEST_WITH_ITEMS' then return false end
	if which and type(which) == 'string' then
		local w = strlower(which)
		if w:find('abandon', 1, true) then return false end
		if w:find('delete', 1, true) then return false end
		if w:find('mail', 1, true) or w:find('send', 1, true) then return true end
	end
	local text = popup.text and popup.text:GetText() or ''
	return isStrangerMailConfirmText(text)
end

local function maybeAutoAcceptPopup(popup)
	if not popup or not popup:IsShown() then return end
	-- Без открытой почты / очереди отправки не трогаем никакие StaticPopup.
	if not (_G.RavenMailSending or mailShown()) then return end
	if not isMailConfirmPopup(popup) then return end
	local text = popup.text and popup.text:GetText() or ''
	-- Текст на OnShow иногда ещё пуст — ретраи в clickAcceptWhenReady.
	local name = recipientName()
	if name == '' then name = nameFromPopupText(text) end
	if name == '' then name = normalize(db()) end
	if name == '' then return end
	if not isKnownRecipient(name) then return end
	if text ~= '' and not isStrangerMailConfirmText(text) then return end
	if text == '' then return end
	remember()
	local which = popup.which
	if which and StaticPopupDialogs and StaticPopupDialogs[which] then
		StaticPopupDialogs[which].startDelay = 0
	end
	clickAcceptWhenReady(popup)
end

-- Пока очередь MailSendSlots шлёт 1=1, попап всплывает на КАЖДОЕ письмо
-- без повторного клика Send — нужен постоянный опрос.
local poller = CreateFrame('Frame')
poller:Hide()
poller.acc = 0
poller:SetScript('OnUpdate', function(self, elapsed)
	if not (_G.RavenMailSending or mailShown()) then
		self:Hide()
		return
	end
	self.acc = (self.acc or 0) + (elapsed or 0)
	if self.acc < 0.15 then return end
	self.acc = 0
	for i = 1, 4 do
		maybeAutoAcceptPopup(_G['StaticPopup' .. i])
	end
end)

local function armMailConfirmWatch()
	remember()
	poller.acc = 0
	poller:Show()
	if C_Timer and C_Timer.After then
		for _, d in ipairs({ 0, 0.1, 0.25, 0.5, 1.0, 1.5, 2.0, 2.5, 3.0, 3.5, 4.0 }) do
			C_Timer.After(d, function()
				for i = 1, 4 do maybeAutoAcceptPopup(_G['StaticPopup' .. i]) end
			end)
		end
	end
end
_G.RavenMailArmConfirmWatch = armMailConfirmWatch

-- Перед отправкой убрать Name- / Name-Realm из поля «Кому».
local function sanitizeToBox()
	local eb = box()
	if not eb then return end
	local raw = eb:GetText() or ''
	local clean = normalize(raw)
	if clean ~= '' and clean ~= raw then
		eb:SetText(clean)
	end
	if clean ~= '' then
		E.db.mailRecipient = clean
	end
end

-- После клика Send — ловим попап с задержкой Accept.
local function hookSendButton()
	local btn = _G.SendMailMailButton
	if not btn or btn._ravenMailSendHook then return end
	btn._ravenMailSendHook = true
	btn:HookScript('PreClick', sanitizeToBox)
	btn:HookScript('OnClick', function()
		armMailConfirmWatch()
	end)
end

-- Stock SendMail(target, ...) — на случай вызова без кнопки (очередь вложений).
if type(_G.SendMail) == 'function' and not _G.RavenMailSendMailHooked then
	_G.RavenMailSendMailHooked = true
	local origSendMail = _G.SendMail
	_G.SendMail = function(target, subject, body)
		sanitizeToBox()
		target = normalize(target)
		return origSendMail(target, subject, body)
	end
end

local function hookPopups()
	for i = 1, 4 do
		local p = _G['StaticPopup' .. i]
		if p and not p._ravenMailKnownHook then
			p._ravenMailKnownHook = true
			p:HookScript('OnShow', function(self)
				maybeAutoAcceptPopup(self)
				if _G.RavenMailSending or mailShown() then
					armMailConfirmWatch()
				end
			end)
		end
	end
	if type(hooksecurefunc) == 'function' and not _G.RavenMailStaticPopupHooked then
		_G.RavenMailStaticPopupHooked = true
		-- Раньше: любой StaticPopup_Show → arm + clickAccept ВСЕХ показанных попапов,
		-- если a1 похож на знакомого получателя → авто-Accept на ABANDON_QUEST и др.
		hooksecurefunc('StaticPopup_Show', function(which, a1)
			if not (_G.RavenMailSending or mailShown()) then return end
			if type(which) == 'string' then
				local w = strlower(which)
				if w:find('abandon', 1, true) or w:find('delete', 1, true) then return end
			end
			armMailConfirmWatch()
			if type(a1) == 'string' and isKnownRecipient(a1) then
				C_Timer.After(0, function()
					for i = 1, 4 do
						local p = _G['StaticPopup' .. i]
						if p and p:IsShown() and isMailConfirmPopup(p) then
							clickAccept(p)
						end
					end
				end)
			end
		end)
	end
end

local watcher = CreateFrame('Frame')
watcher:RegisterEvent('PLAYER_LOGIN')
watcher:RegisterEvent('MAIL_SHOW')
watcher:RegisterEvent('MAIL_SEND_SUCCESS')
watcher:RegisterEvent('ADDON_LOADED')
-- После удачной отправки слоты вложений на Raven иногда остаются занятыми —
-- следующий Shift-клик копится до 12 и сыпется «cannot attach more than 12».
local function reviveSendMailInputs()
	-- После Send/Clear на Raven поля иногда остаются мёртвыми.
	local eb = box()
	if eb then
		if eb.Enable then eb:Enable() end
		if eb.EnableMouse then eb:EnableMouse(true) end
	end
	for _, name in ipairs({ 'SendMailSubjectEditBox', 'SendMailBodyEditBox', 'SendMailNameEditBox' }) do
		local f = _G[name]
		if f then
			if f.Enable then f:Enable() end
			if f.EnableMouse then f:EnableMouse(true) end
		end
	end
	if _G.SendMailFrame then
		_G.SendMailFrame:EnableMouse(true)
		if _G.SendMailFrame.EnableKeyboard then _G.SendMailFrame:EnableKeyboard(true) end
	end
	if _G.MailFrame then
		_G.MailFrame:EnableMouse(true)
	end
end

local function clearStuckAttachments()
	local saved = normalize(db())
	-- Не ClearSendMail: на Raven после него Send Mail часто «залипает»
	-- (нельзя писать в поля, окно живо но мёртвое). Только снять вложения.
	if type(ClickSendMailItemButton) == 'function' then
		for i = (ATTACHMENTS_MAX_SEND or 12), 1, -1 do
			if (HasSendMailItem and HasSendMailItem(i)) or (GetSendMailItem and GetSendMailItem(i)) then
				pcall(ClickSendMailItemButton, i, true)
			end
		end
	end
	if ClearCursor then pcall(ClearCursor) end
	reviveSendMailInputs()
	if saved ~= '' then
		local eb = box()
		if eb then eb:SetText(saved) end
	end
end

watcher:SetScript('OnEvent', function(_, event)
	if event == 'ADDON_LOADED' then
		hookSendButton()
		return
	end
	if event == 'PLAYER_LOGIN' then
		db()
		hookPopups()
		hookSendButton()
		return
	end
	if event == 'MAIL_SHOW' then
		hookPopups()
		hookSendButton()
		C_Timer.After(0, fill)
		C_Timer.After(0.2, fill)
		return
	end
	if event == 'MAIL_SEND_SUCCESS' then
		remember()
		_G.RavenMailSending = nil
		poller:Hide()
		-- MailAttach24 досыпает очередь — не чистим слоты между паками.
		if not _G.RavenMailQueueActive then
			C_Timer.After(0, clearStuckAttachments)
			C_Timer.After(0.2, reviveSendMailInputs)
		end
		C_Timer.After(0.15, fill)
		return
	end
	remember()
end)

-- Сохраняем по мере ввода.
local edit = CreateFrame('Frame')
edit:SetScript('OnUpdate', function(self)
	if not mailShown() then return end
	self.acc = (self.acc or 0) + 1
	if self.acc < 30 then return end
	self.acc = 0
	remember()
end)

-- Клиентское сообщение в чат «вы не знаете этого игрока».
if ChatFrame_AddMessageEventFilter then
	local function filter(_, _, msg)
		if not mailShown() then return false end
		local text = tostring(msg or '')
		if text:find('не знаете этого игрока', 1, true)
			or text:find("don't know this player", 1, true)
			or text:find('Unknown player', 1, true) then
			return true
		end
		return false
	end
	ChatFrame_AddMessageEventFilter('UI_ERROR_MESSAGE', filter)
	ChatFrame_AddMessageEventFilter('UI_INFO_MESSAGE', filter)
end

hookPopups()
hookSendButton()

SLASH_MAILTO1 = '/mailto'
SlashCmdList['MAILTO'] = function(msg)
	msg = string.lower(msg or '')
	if msg == 'clear' then
		E.db.mailRecipient = ''
		E:Print('MailRecipient: очищено')
	else
		E:Print('MailRecipient: ' .. (db() == '' and '(пусто)' or db()))
	end
end
