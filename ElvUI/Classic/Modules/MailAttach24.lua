-- MailAttach24 :: вложения Send Mail + жёлтый контур в рюкзаке.
-- Пока UI_MAX = CLIENT_MAX (12): без очереди 13–24 и без автодосылки.
-- Клиент всё равно принимает только ATTACHMENTS_MAX_SEND за одно письмо.

local E = unpack(ElvUI)
if type(E) ~= 'table' then return end

-- Временно сток: только 12 слотов (очередь/автоSend выключены).
local UI_MAX = ATTACHMENTS_MAX_SEND or 12
local PER_ROW = 7
local CLIENT_MAX = ATTACHMENTS_MAX_SEND or 12

local RIVALS = { 'CinderMail', 'Postal', 'TurtleMail', 'BulkMail2', 'Aegis_Courier' }
do
	local rival
	for _, name in ipairs(RIVALS) do
		local loaded = (type(C_AddOns) == 'table' and C_AddOns.IsAddOnLoaded and C_AddOns.IsAddOnLoaded(name))
			or (type(IsAddOnLoaded) == 'function' and IsAddOnLoaded(name))
		if loaded then rival = name; break end
	end
	if rival then
		-- Иначе две очереди дерутся. Выключи CinderMail/Postal, чтобы работали 24 слота ElvUI.
		local f = CreateFrame('Frame')
		f:RegisterEvent('PLAYER_LOGIN')
		f:SetScript('OnEvent', function()
			E:Print('|cffff9933MailAttach24|r: выключен — загружен ' .. rival .. '. Отключи его для 24 слотов.')
		end)
		return
	end
end

local queue = {} -- { bag, slot, link }
local lastTo, lastSubject, lastBody
local batch -- { to, subject, n, total }
local queueButtons = {}
local label
local pendingBatch = false
local autoSending = false -- после первого Send досылаем очередь сами
local batchRetry = 0
local cursorBag -- { bag, slot } while dragging from bags
local bagBorderPending = false
-- orig* снимаем в момент install, не при загрузке файла (иначе рвём чужие обёртки).
local origUseContainerItem
local origPickupContainerItem
local origClickSendMail
local wrapsInstalled = false
local bagBorderHooked = false

-- Пауза после MAIL_SEND_SUCCESS до сборки следующей пачки (TurtleMail — сразу в OnUpdate).
local BATCH_DELAY = 0.15
local SEND_DELAY = 0.05

-- Жёлтый контур в рюкзаке на предметы, уже в письме / в очереди 13–24.
local MAIL_BORDER_R, MAIL_BORDER_G, MAIL_BORDER_B = 1, 0.85, 0.15

local function say(msg)
	E:Print('|cffff9933MailAttach|r: ' .. msg)
end

local function mailSendOpen()
	return _G.SendMailFrame and _G.SendMailFrame:IsVisible()
end

local function queueHas(bag, slot)
	for _, e in ipairs(queue) do
		if e.bag == bag and e.slot == slot then return true end
	end
	return false
end

-- Клиентские вложения (1–12) остаются в сумке с lock; очередь 13–24 — без lock.
local function isOutgoing(bag, slot)
	if not mailSendOpen() or bag == nil or slot == nil then return false end
	if queueHas(bag, slot) then return true end
	local _, _, locked = GetContainerItemInfo(bag, slot)
	return locked and true or false
end
_G.RavenMailIsOutgoing = isOutgoing

local function slotBagCoords(slot, virtOn)
	if virtOn then
		local real = slot.ravenReal
		if not real then return nil end
		return real.bag, real.slot
	end
	return slot.BagID, slot.SlotID
end

local function refreshBagBorders()
	-- Лёгкий проход без UpdateAllSlots: только жёлтый контур на исходящих.
	if bagBorderPending then return end
	bagBorderPending = true
	C_Timer.After(0.05, function()
		bagBorderPending = false
		if not mailSendOpen() then return end
		local B = E.GetModule and E:GetModule('Bags', true)
		if not (B and B.BagFrame and B.BagFrame.Bags and B.BagFrame:IsShown()) then return end
		local virtOn = B.RavenVirtualActive and B:RavenVirtualActive('bags')
		for _, bag in pairs(B.BagFrame.Bags) do
			if type(bag) == 'table' then
				for _, slot in pairs(bag) do
					if type(slot) == 'table' and slot.SetBackdropBorderColor and slot.hasItem then
						local b, s = slotBagCoords(slot, virtOn)
						if b ~= nil and isOutgoing(b, s) then
							slot.forcedBorderColors = { MAIL_BORDER_R, MAIL_BORDER_G, MAIL_BORDER_B, 1 }
							slot:SetBackdropBorderColor(MAIL_BORDER_R, MAIL_BORDER_G, MAIL_BORDER_B, 1)
							if slot.newItemGlow then
								slot.newItemGlow:SetVertexColor(MAIL_BORDER_R, MAIL_BORDER_G, MAIL_BORDER_B, 1)
							end
						end
					end
				end
			end
		end
	end)
end

local function hookBagBorders()
	if bagBorderHooked then return end
	local B = E.GetModule and E:GetModule('Bags', true)
	if not (B and B.UpdateSlotColors) then return end
	bagBorderHooked = true
	hooksecurefunc(B, 'UpdateSlotColors', function(_, slot)
		if not slot or not mailSendOpen() then return end
		-- Вирт включён → только вирт-ячейки (ravenReal). Иначе обычный ElvUI-рюкзак.
		local virtOn = B.RavenVirtualActive and B:RavenVirtualActive('bags')
		local bag, sid = slotBagCoords(slot, virtOn)
		if bag == nil then return end
		if not isOutgoing(bag, sid) then return end
		slot.forcedBorderColors = { MAIL_BORDER_R, MAIL_BORDER_G, MAIL_BORDER_B, 1 }
		slot:SetBackdropBorderColor(MAIL_BORDER_R, MAIL_BORDER_G, MAIL_BORDER_B, 1)
		if slot.newItemGlow then
			slot.newItemGlow:SetVertexColor(MAIL_BORDER_R, MAIL_BORDER_G, MAIL_BORDER_B, 1)
		end
	end)
end

local function clientAttached()
	local n = 0
	for i = 1, CLIENT_MAX do
		if HasSendMailItem and HasSendMailItem(i) then n = n + 1 end
	end
	return n
end

local function freeClientSlot()
	for i = 1, CLIENT_MAX do
		if not (HasSendMailItem and HasSendMailItem(i)) then return i end
	end
end

local function locate(entry)
	local _, _, locked, _, _, _, link = GetContainerItemInfo(entry.bag, entry.slot)
	if link == entry.link and not locked then return entry.bag, entry.slot end
	for bag = BACKPACK_CONTAINER or 0, NUM_BAG_SLOTS or 4 do
		for slot = 1, GetContainerNumSlots(bag) or 0 do
			local _, _, l2, _, _, _, link2 = GetContainerItemInfo(bag, slot)
			if link2 == entry.link and not l2 then return bag, slot end
		end
	end
end

local function attach(bag, slot, index)
	local pick = origPickupContainerItem or PickupContainerItem
	local click = origClickSendMail or ClickSendMailItemButton
	pick(bag, slot)
	click(index)
	if CursorHasItem and CursorHasItem() then ClearCursor() end
	return HasSendMailItem and HasSendMailItem(index)
end

local function skinButton(btn)
	if not btn or btn._ravenMailSkinned then return end
	btn._ravenMailSkinned = true
	if btn.StripTextures then btn:StripTextures() end
	if btn.SetTemplate then btn:SetTemplate(nil, true) end
	if btn.StyleButton then btn:StyleButton(nil, true) end
end

local function paintIcon(btn, texture, count, quality)
	skinButton(btn)
	if texture then
		btn:SetNormalTexture(texture)
		local icon = btn:GetNormalTexture()
		if icon then
			if E.TexCoords then icon:SetTexCoord(unpack(E.TexCoords)) end
			if icon.SetInside then icon:SetInside() end
		end
	else
		btn:SetNormalTexture(nil)
	end
	local countFS = _G[btn:GetName() .. 'Count']
	if countFS then
		if count and count > 1 then
			countFS:SetText(count)
			countFS:Show()
		else
			countFS:Hide()
		end
	end
	if quality and quality > 1 and GetItemQualityColor then
		local r, g, b = GetItemQualityColor(quality)
		if btn.SetBackdropBorderColor then btn:SetBackdropBorderColor(r, g, b) end
	elseif btn.SetBackdropBorderColor and E.media and E.media.bordercolor then
		btn:SetBackdropBorderColor(unpack(E.media.bordercolor))
	end
end

local function updateQueueButtons()
	for i = 1, (UI_MAX - CLIENT_MAX) do
		local btn = queueButtons[i]
		if not btn then break end
		local entry = queue[i]
		if not entry then
			paintIcon(btn, nil)
		else
			local bag, slot = locate(entry)
			local tex, count, _, quality
			if bag then
				tex, count, _, quality = GetContainerItemInfo(bag, slot)
				entry.bag, entry.slot = bag, slot
			end
			if not tex and entry.link then
				tex = GetItemIcon and GetItemIcon(entry.link)
				local _, _, q = GetItemInfo(entry.link)
				quality = q
			end
			paintIcon(btn, tex, count or 1, quality)
		end
	end
end

local function updateLabel()
	if not label then return end
	local n = clientAttached()
	local q = #queue
	-- Подпись только когда есть очередь на следующее письмо — иначе как сток, без текста.
	if q > 0 then
		label:SetText(('%d attached, %d waiting for next mail'):format(n, q))
		label:Show()
	else
		label:Hide()
	end
end

local function hideExtraQueueButtons()
	-- Старые кнопки 13–24 после отката на 12: спрятать, если остались в сессии.
	for i = 1, 12 do
		local btn = _G['RavenMailQueue' .. i]
		if btn then
			btn:Hide()
			btn:EnableMouse(false)
		end
	end
end

local function layout()
	local frame = _G.SendMailFrame
	if not frame then return end
	-- Режим 12: сток сам раскладывает вложения. Наш layout + SendMailFrame_Update
	-- после Send даёт каскад SetPoint и вешает окно (RavenDiag: fps~12, DLL чистый).
	if UI_MAX <= CLIENT_MAX then
		hideExtraQueueButtons()
		return
	end

	-- Как сток: ряды растут по заполнению (+ пустой ряд, когда текущий полный).
	local filled = clientAttached() + #queue
	local maxRows = math.ceil(UI_MAX / PER_ROW)
	local rows = 1
	local temp = filled
	while temp >= PER_ROW and rows < maxRows do
		rows = rows + 1
		temp = temp - PER_ROW
	end
	if filled > 0 and (filled % PER_ROW) == 0 and filled < UI_MAX and rows < maxRows then
		rows = rows + 1
	end
	if filled == 0 then rows = 1 end
	local showCount = math.min(UI_MAX, rows * PER_ROW)

	local first = _G.SendMailAttachment1
	if not first then return end
	skinButton(first)
	local iconx = first:GetWidth() + 2
	local icony = first:GetHeight() + 2
	local marginxl, marginxr = 14, 46
	local areax = frame:GetWidth() - marginxl - marginxr
	local gapx1 = math.floor((areax - (iconx * PER_ROW)) / math.max(PER_ROW - 1, 1))
	local gapx2 = math.floor((areax - (iconx * PER_ROW) - (gapx1 * (PER_ROW - 1))) / 2)
	local gapy1, gapy2 = 5, 6
	local areay = (gapy2 * 2) + (gapy1 * (rows - 1)) + (icony * rows)
	local indentx = marginxl + gapx2 + 17
	local indenty = 170 + gapy2 + icony - 13
	local tabx = (iconx + gapx1) - 3
	local taby = icony + gapy1

	local scroll = _G.SendMailScrollFrame
	if scroll then
		local scrollHeight = 249 - areay
		if scrollHeight < 60 then scrollHeight = 60 end
		scroll:SetHeight(scrollHeight)
		if _G.SendMailScrollChildFrame then
			_G.SendMailScrollChildFrame:SetHeight(scrollHeight)
		end
	end

	local function place(btn, index)
		if index > showCount then
			btn:Hide()
			btn:EnableMouse(false)
			return
		end
		local zero = index - 1
		local cx = zero % PER_ROW
		local cy = rows - 1 - math.floor(zero / PER_ROW)
		btn:ClearAllPoints()
		btn:SetPoint('TOPLEFT', frame, 'BOTTOMLEFT', indentx + tabx * cx, indenty + taby * cy)
		btn:Show()
		btn:EnableMouse(true)
		btn:SetAlpha(1)
	end

	for i = 1, CLIENT_MAX do
		local btn = _G['SendMailAttachment' .. i]
		if btn then
			skinButton(btn)
			place(btn, i)
		end
	end
	-- спрятать лишние стоковые 13–16, если есть
	for i = CLIENT_MAX + 1, (ATTACHMENTS_MAX or 16) do
		local btn = _G['SendMailAttachment' .. i]
		if btn and not btn._ravenQueueBtn then
			btn:Hide()
			btn:EnableMouse(false)
		end
	end
	for i = 1, (UI_MAX - CLIENT_MAX) do
		local btn = queueButtons[i]
		if btn then
			place(btn, CLIENT_MAX + i)
		end
	end
	updateQueueButtons()
	updateLabel()
	if label and _G.SendMailAttachment1 and _G.SendMailAttachment1:IsShown() then
		label:ClearAllPoints()
		label:SetPoint('BOTTOMLEFT', _G.SendMailAttachment1, 'TOPLEFT', 0, 2)
	end
	refreshBagBorders()
end

local function addToQueue(bag, slot)
	-- UI_MAX == CLIENT_MAX: очереди нет — как сток, сначала отправь письмо.
	if UI_MAX <= CLIENT_MAX then
		say(('Mail holds %d items. Send first.'):format(CLIENT_MAX))
		return false
	end
	local _, count, locked, _, _, _, link = GetContainerItemInfo(bag, slot)
	if not link then return false end
	if locked then say('Item busy.'); return false end
	if queueHas(bag, slot) then return true end
	if #queue >= (UI_MAX - CLIENT_MAX) then
		say(('Queue full (%d). Send first.'):format(UI_MAX - CLIENT_MAX))
		return false
	end
	queue[#queue + 1] = { bag = bag, slot = slot, link = link }
	layout()
	return true
end

local function removeQueueIndex(i)
	if not queue[i] then return end
	table.remove(queue, i)
	layout()
end

local function tryAttachOrQueue(bag, slot)
	if CursorHasItem and CursorHasItem() then return end
	local k = freeClientSlot()
	if k then
		attach(bag, slot, k)
		layout()
		return
	end
	addToQueue(bag, slot)
end

local function onQueueClick(self, button)
	local idx = self.ravenQueueIndex
	if not idx then return end
	if button == 'RightButton' then
		removeQueueIndex(idx)
		ClearCursor()
		cursorBag = nil
		return
	end
	if cursorBag or (CursorHasItem and CursorHasItem()) then
		local bag, slot = cursorBag and cursorBag[1], cursorBag and cursorBag[2]
		if bag and slot then
			ClearCursor()
			cursorBag = nil
			-- в очередь на этот индекс / в конец
			if not queue[idx] then
				addToQueue(bag, slot)
			else
				tryAttachOrQueue(bag, slot)
			end
		end
		return
	end
	local entry = queue[idx]
	if entry then
		removeQueueIndex(idx)
		local bag, slot = locate(entry)
		if bag then tryAttachOrQueue(bag, slot) end
	end
end

local function createQueueButtons()
	local parent = _G.SendMailFrame
	if not parent then return end
	if UI_MAX <= CLIENT_MAX then
		hideExtraQueueButtons()
		return
	end
	local tpl = _G.SendMailAttachment1
	local w, h = 37, 37
	if tpl then w, h = tpl:GetSize() end

	for i = 1, (UI_MAX - CLIENT_MAX) do
		local name = 'RavenMailQueue' .. i
		local btn = _G[name]
		if not btn then
			-- Без шаблона SendMailAttachment: его OnClick зовёт ClickSendMailItemButton → ERR_MAIL_INVALID_ATTACHMENT_SLOT.
			btn = CreateFrame('Button', name, parent)
			btn:SetSize(w, h)
			local bg = btn:CreateTexture(nil, 'BACKGROUND')
			bg:SetTexture([[Interface\Buttons\UI-Slot-Background]])
			bg:SetSize(w + 2, h + 2)
			bg:SetPoint('TOPLEFT', -1, 1)
			bg:SetTexCoord(0, 0.640625, 0, 0.640625)
			local fs = btn:CreateFontString(name .. 'Count', 'ARTWORK', 'NumberFontNormal')
			fs:SetPoint('BOTTOMRIGHT', -2, 2)
			fs:Hide()
			btn:SetHighlightTexture([[Interface\Buttons\ButtonHilight-Square]], 'ADD')
			btn:RegisterForClicks('LeftButtonUp', 'RightButtonUp')
			btn:RegisterForDrag('LeftButton')
			btn:SetScript('OnClick', onQueueClick)
			btn:SetScript('OnReceiveDrag', function(self) onQueueClick(self, 'LeftButton') end)
			btn:SetScript('OnEnter', function(self)
				GameTooltip:SetOwner(self, 'ANCHOR_RIGHT')
				local e = queue[self.ravenQueueIndex]
				if e then
					local bag, slot = locate(e)
					if bag then
						GameTooltip:SetBagItem(bag, slot)
					elseif e.link then
						GameTooltip:SetHyperlink(e.link)
					else
						GameTooltip:SetText('Queued attachment')
					end
				else
					GameTooltip:SetText(_G.ATTACHMENT_TEXT or 'Attachment', 1, 1, 1)
					GameTooltip:AddLine('Queued for next mail after Send', 0.7, 0.7, 0.7)
					GameTooltip:Show()
				end
			end)
			btn:SetScript('OnLeave', GameTooltip_Hide)
		end
		btn.ravenQueueIndex = i
		btn._ravenQueueBtn = true
		queueButtons[i] = btn
		skinButton(btn)
	end

	if not label then
		label = parent:CreateFontString(nil, 'OVERLAY', 'GameFontNormalSmall')
		label:SetJustifyH('LEFT')
	end
end

local function clearClientAttachments()
	local click = origClickSendMail or ClickSendMailItemButton
	for i = CLIENT_MAX, 1, -1 do
		if HasSendMailItem and HasSendMailItem(i) then
			pcall(click, i, true)
		end
	end
	if ClearCursor then ClearCursor() end
end

local function clearSendMoney()
	-- Деньги/COD только в первом письме пачки (как TurtleMail без «COD all»).
	if SetSendMailMoney then pcall(SetSendMailMoney, 0) end
	if SetSendMailCOD then pcall(SetSendMailCOD, 0) end
	if MoneyInputFrame_ResetMoney and _G.SendMailMoney then
		pcall(MoneyInputFrame_ResetMoney, _G.SendMailMoney)
	end
end

local function subjectForBatch(n)
	local sub = (batch and batch.subject) or ''
	if sub == '' then
		local name = GetSendMailItem and GetSendMailItem(1)
		sub = name or lastSubject or 'Items'
		sub = tostring(sub):gsub('%s*%[%d+/%d+%]$', '')
		if batch then batch.subject = sub end
	end
	local total = (batch and batch.total) or n
	return ('%s [%d/%d]'):format(sub, n, total)
end

local function fireAutoSend(subject)
	if not (autoSending and batch and batch.to and mailSendOpen()) then return end
	clearSendMoney()
	if _G.SendMailNameEditBox then _G.SendMailNameEditBox:SetText(batch.to) end
	if _G.SendMailSubjectEditBox then _G.SendMailSubjectEditBox:SetText(subject) end
	_G.RavenMailQueueActive = #queue > 0
	_G.RavenMailSending = true
	SendMail(batch.to, subject, lastBody or '')
end

local function nextBatch()
	pendingBatch = false
	if #queue == 0 then
		batch = nil
		autoSending = false
		batchRetry = 0
		_G.RavenMailQueueActive = false
		layout()
		return
	end
	if not mailSendOpen() then
		-- почта закрыта — очередь ждёт следующего MAIL_SHOW / Send
		return
	end

	-- Снять остатки прошлого письма без ClearSendMail (он трёт «Кому»).
	clearClientAttachments()

	if not batch then
		local base = (lastSubject or ''):gsub('%s*%[%d+/%d+%]$', '')
		local to = lastTo
		if (not to or to == '') and _G.SendMailNameEditBox then
			to = _G.SendMailNameEditBox:GetText()
		end
		batch = {
			to = to,
			subject = base,
			n = 1,
			total = 1 + math.ceil(#queue / CLIENT_MAX),
		}
	end
	batch.n = batch.n + 1

	local attached, lost = 0, 0
	local deferred = {}
	while attached < CLIENT_MAX and #queue > 0 do
		local entry = table.remove(queue, 1)
		local bag, slot = locate(entry)
		local k = freeClientSlot()
		if not k then
			table.insert(queue, 1, entry)
			break
		end
		if bag and attach(bag, slot, k) then
			attached = attached + 1
			batchRetry = 0
		else
			-- слот ещё locked после прошлого письма — попробуем в следующем тике
			if bag then
				deferred[#deferred + 1] = entry
			else
				lost = lost + 1
			end
		end
	end
	for i = #deferred, 1, -1 do
		table.insert(queue, 1, deferred[i])
	end

	if batch.to and _G.SendMailNameEditBox then
		_G.SendMailNameEditBox:SetText(batch.to)
	end

	local sub
	if attached > 0 then
		sub = subjectForBatch(batch.n)
		if _G.SendMailSubjectEditBox then
			_G.SendMailSubjectEditBox:SetText(sub)
		end
	end

	if lost > 0 then say(lost .. ' queued item(s) left the bags.') end
	layout()

	if attached > 0 then
		_G.RavenMailQueueActive = (#queue > 0) or autoSending
		if autoSending then
			say(('Sending %d item(s) [%d/%d]…'):format(attached, batch.n, batch.total))
			C_Timer.After(SEND_DELAY, function()
				fireAutoSend(sub)
			end)
		else
			say(('Next mail ready: %d item(s) [%d/%d]. Press Send.'):format(attached, batch.n, batch.total))
		end
		if #queue == 0 and not autoSending then batch = nil end
		return
	end

	-- Ничего не вложилось: короткий retry (lock после MAIL_SEND_SUCCESS).
	if #queue > 0 and batchRetry < 3 then
		batchRetry = batchRetry + 1
		batch.n = batch.n - 1 -- не считаем пустую попытку
		pendingBatch = true
		C_Timer.After(BATCH_DELAY, nextBatch)
		return
	end

	say('Could not attach queued items.')
	autoSending = false
	batchRetry = 0
	_G.RavenMailQueueActive = false
	batch = nil
end

local function uninstallWraps()
	if not wrapsInstalled then return end
	if origUseContainerItem then UseContainerItem = origUseContainerItem end
	if origPickupContainerItem then PickupContainerItem = origPickupContainerItem end
	if origClickSendMail then ClickSendMailItemButton = origClickSendMail end
	wrapsInstalled = false
	origUseContainerItem, origPickupContainerItem, origClickSendMail = nil, nil, nil
end

local function installWraps()
	-- Режим 12 слотов: обёртки не нужны. После Send на Raven HasSendMailItem
	-- иногда врёт «занято» → wrap уводил клик в addToQueue и глотал attach.
	if UI_MAX <= CLIENT_MAX then
		uninstallWraps()
		return
	end
	if wrapsInstalled then return end
	origUseContainerItem = UseContainerItem
	origPickupContainerItem = PickupContainerItem
	origClickSendMail = ClickSendMailItemButton

	-- Только пока открыт Send Mail: иначе не трогаем рюкзак в бою/мире.
	UseContainerItem = function(bag, slot, onself)
		if mailSendOpen() and not IsShiftKeyDown() and not IsControlKeyDown() and not IsAltKeyDown() then
			if not freeClientSlot() then
				addToQueue(bag, slot)
				return
			end
		end
		return origUseContainerItem(bag, slot, onself)
	end

	PickupContainerItem = function(bag, slot)
		if mailSendOpen() then cursorBag = { bag, slot } end
		return origPickupContainerItem(bag, slot)
	end

	if type(origClickSendMail) == 'function' then
		ClickSendMailItemButton = function(index, clearing)
			if clearing then return origClickSendMail(index, clearing) end
			if mailSendOpen() and not freeClientSlot() then
				local bag = cursorBag and cursorBag[1]
				local slot = cursorBag and cursorBag[2]
				if bag and slot and GetContainerItemInfo(bag, slot) then
					addToQueue(bag, slot)
					ClearCursor()
					cursorBag = nil
					return
				end
			end
			return origClickSendMail(index, clearing)
		end
	end
	wrapsInstalled = true
end

local function hookBags()
	if _G.RavenMailAttach24BagHooked then return end
	_G.RavenMailAttach24BagHooked = true

	if type(hooksecurefunc) == 'function' then
		hooksecurefunc('ContainerFrameItemButton_OnModifiedClick', function(self, button)
			if button ~= 'LeftButton' or not IsAltKeyDown() then return end
			if IsShiftKeyDown() or IsControlKeyDown() then return end
			if not mailSendOpen() then return end
			local parent = self:GetParent()
			if not parent then return end
			tryAttachOrQueue(parent:GetID(), self:GetID())
		end)

		-- Только при очереди 13–24: иначе SendMailFrame_Update→layout после Send = фриз.
		if UI_MAX > CLIENT_MAX then
			hooksecurefunc('SendMailFrame_Update', function()
				layout()
			end)
		end

		hooksecurefunc('SendMail', function(to, subject, body)
			lastTo, lastSubject, lastBody = to, subject, body or lastBody or ''
			if #queue > 0 then
				autoSending = true
				_G.RavenMailQueueActive = true
				if not batch then
					local base = (subject or ''):gsub('%s*%[%d+/%d+%]$', '')
					batch = {
						to = to,
						subject = base,
						n = 1,
						total = 1 + math.ceil(#queue / CLIENT_MAX),
					}
				end
			else
				-- Нет очереди: не блокируем ClearSendMail у MailRecipient.
				autoSending = false
				_G.RavenMailQueueActive = false
			end
		end)

		if ChatFrame_AddMessageEventFilter then
			ChatFrame_AddMessageEventFilter('UI_ERROR_MESSAGE', function(_, _, msg)
				if not mailSendOpen() then return false end
				local text = tostring(msg or '')
				local err = _G.ERR_MAIL_INVALID_ATTACHMENT_SLOT or 'cannot attach more than 12'
				if text == err or text:find('cannot attach more than', 1, true) then
					return true
				end
				return false
			end)
		end
	end
end

local f = CreateFrame('Frame')
f:RegisterEvent('PLAYER_LOGIN')
f:RegisterEvent('MAIL_SHOW')
f:RegisterEvent('MAIL_CLOSED')
f:RegisterEvent('MAIL_SEND_SUCCESS')
f:RegisterEvent('MAIL_SEND_INFO_UPDATE')
f:RegisterEvent('BAG_UPDATE')
f:RegisterEvent('CURSOR_UPDATE')
f:SetScript('OnEvent', function(_, event)
	if event == 'CURSOR_UPDATE' then
		if not (CursorHasItem and CursorHasItem()) then cursorBag = nil end
		return
	end
	if event == 'PLAYER_LOGIN' then
		CLIENT_MAX = ATTACHMENTS_MAX_SEND or 12
		hookBags()
		hookBagBorders()
		return
	end
	if event == 'MAIL_SHOW' then
		CLIENT_MAX = ATTACHMENTS_MAX_SEND or 12
		wipe(queue)
		autoSending = false
		createQueueButtons()
		hookBags()
		hookBagBorders()
		installWraps()
		layout()
		return
	end
	if event == 'MAIL_SEND_INFO_UPDATE' then
		if mailSendOpen() then
			if UI_MAX > CLIENT_MAX then layout() end
			refreshBagBorders()
		end
		return
	end
	if event == 'BAG_UPDATE' then
		-- Не layout на BAG_UPDATE. Контур — редко, через MAIL_SEND_INFO_UPDATE.
		return
	end
	if event == 'MAIL_SEND_SUCCESS' then
		_G.RavenMailSending = nil
		if #queue > 0 and not pendingBatch then
			pendingBatch = true
			_G.RavenMailQueueActive = true
			batchRetry = 0
			C_Timer.After(BATCH_DELAY, nextBatch)
		else
			if autoSending then
				say('All queued mails sent.')
			end
			autoSending = false
			batch = nil
			batchRetry = 0
			_G.RavenMailQueueActive = false
		end
		return
	end
	if event == 'MAIL_CLOSED' then
		if #queue > 0 then say(#queue .. ' queued item(s) not sent.') end
		wipe(queue)
		batch = nil
		pendingBatch = false
		autoSending = false
		batchRetry = 0
		_G.RavenMailQueueActive = false
		_G.RavenMailSending = nil
		uninstallWraps()
	end
end)
