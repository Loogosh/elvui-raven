-- AltInventory :: cross-character item counts (equip / bags / bank / mail).
-- Stage 1: E.global.ravenAltInventory (ElvUI SV) — works without HDB.
-- Stage 2: mirror to CustomData\AltItems.db via LibRavenDB (shared with RavenAltItems on 1.18).
-- SV updates immediately; HDB flush debounced (avoids hitch on mail/bank moves).

local E = unpack(ElvUI)
if type(E) ~= 'table' then return end

local AI = E:NewModule('AltInventory', 'AceEvent-3.0')

local GetContainerNumSlots = GetContainerNumSlots or (C_Container and C_Container.GetContainerNumSlots)
local GetContainerItemLink = GetContainerItemLink or (C_Container and C_Container.GetContainerItemLink)
local GetContainerItemInfo = GetContainerItemInfo or (C_Container and C_Container.GetContainerItemInfo)

local DB_FILE = 'AltItems.db'
local BAG_IDS = { 0, 1, 2, 3, 4 }
local BANK_IDS = { -1, 5, 6, 7, 8, 9, 10, 11 }
-- 0 = ammo; 1..19 = classic equipment (shirt/tabard included).
local EQUIP_SLOT_MIN, EQUIP_SLOT_MAX = 0, 19
local SLOT_ORDER = { 'equip', 'bag', 'bank', 'mail' }
local HDB_DEBOUNCE = 0.75

local RDB, handle, hdbReady
local dirty = { equip = false, bag = false, bank = false, mail = false }
local flushTimer

local function SqlQuote(v)
	if v == nil then return 'NULL' end
	return "'" .. tostring(v):gsub("'", "''") .. "'"
end

local function ItemIDFromLink(link)
	if type(link) ~= 'string' then return nil end
	local id = link:match('item:(%d+)')
	return id and tonumber(id) or nil
end

local function ContainerStack(bag, slot)
	if not GetContainerItemInfo then return 0, nil end
	local a, b, c, d, e, f, g, h, i, j = GetContainerItemInfo(bag, slot)
	if type(a) == 'table' then
		return tonumber(a.stackCount) or 0, a.hyperlink or a.itemLink, tonumber(a.itemID)
	end
	local count = tonumber(b) or 0
	local link = GetContainerItemLink and GetContainerItemLink(bag, slot)
	local itemID = tonumber(j) or ItemIDFromLink(link)
	return count, link, itemID
end

local function CharKey()
	local name = E.myname or UnitName('player') or '?'
	local realm = E.myrealm or GetRealmName() or '?'
	return realm, name
end

local function DB()
	if not E.global then return nil end
	E.global.ravenAltInventory = E.global.ravenAltInventory or { enabled = true, hdb = true, chars = {} }
	local root = E.global.ravenAltInventory
	if root.enabled == nil then root.enabled = true end
	if root.hdb == nil then root.hdb = true end
	root.chars = root.chars or {}
	return root
end

local function CharStore()
	local root = DB()
	if not root then return nil end
	local realm, name = CharKey()
	root.chars[realm] = root.chars[realm] or {}
	local ch = root.chars[realm][name]
	if not ch then
		ch = { equip = {}, bag = {}, bank = {}, mail = {}, updated = 0 }
		root.chars[realm][name] = ch
	end
	ch.equip = ch.equip or {}
	ch.bag = ch.bag or {}
	ch.bank = ch.bank or {}
	ch.mail = ch.mail or {}
	ch.rev = ch.rev or {}
	return ch
end

local function ScanEquip(dest)
	wipe(dest)
	if not GetInventoryItemLink then return end
	for slot = EQUIP_SLOT_MIN, EQUIP_SLOT_MAX do
		local link = GetInventoryItemLink('player', slot)
		local itemID = ItemIDFromLink(link)
		if itemID then
			local count = 1
			if GetInventoryItemCount then
				count = tonumber(GetInventoryItemCount('player', slot)) or 1
			end
			if count < 1 then count = 1 end
			dest[itemID] = (dest[itemID] or 0) + count
		end
	end
end

local function ScanBags(bagList, dest)
	wipe(dest)
	if not GetContainerNumSlots then return end
	for i = 1, #bagList do
		local bag = bagList[i]
		local slots = GetContainerNumSlots(bag) or 0
		for slot = 1, slots do
			local count, link, itemID = ContainerStack(bag, slot)
			if count > 0 then
				itemID = itemID or ItemIDFromLink(link)
				if itemID then
					dest[itemID] = (dest[itemID] or 0) + count
				end
			end
		end
	end
end

local function HDBReady()
	local root = DB()
	if root and root.hdb == false then return false end
	if hdbReady and handle then return true end
	if not LibStub then return false end
	local lib = LibStub('LibRavenDB-1.0', true)
	if not (lib and lib.Available and lib:Available()) then return false end
	RDB = lib
	local h, err = lib:Handle(DB_FILE)
	if not h then return false end
	lib:Execute(h, 'PRAGMA journal_mode=DELETE;')
	lib:Execute(h, 'PRAGMA synchronous=NORMAL;')
	lib:Execute(h, [[CREATE TABLE IF NOT EXISTS alt_items (
  realm TEXT NOT NULL,
  name TEXT NOT NULL,
  slot TEXT NOT NULL,
  item_id INTEGER NOT NULL,
  count INTEGER NOT NULL,
  PRIMARY KEY (realm, name, slot, item_id)
);]])
	lib:Execute(h, [[CREATE TABLE IF NOT EXISTS alt_meta (
  realm TEXT NOT NULL,
  name TEXT NOT NULL,
  slot TEXT NOT NULL,
  updated INTEGER NOT NULL,
  PRIMARY KEY (realm, name, slot)
);]])
	handle, hdbReady = h, true
	return true
end

local function PushSlot(realm, name, slot, bucket)
	if not HDBReady() then return false end
	RDB:Execute(handle, 'BEGIN;')
	RDB:Execute(handle, format(
		'DELETE FROM alt_items WHERE realm=%s AND name=%s AND slot=%s;',
		SqlQuote(realm), SqlQuote(name), SqlQuote(slot)))
	for itemID, count in pairs(bucket or {}) do
		local id, n = tonumber(itemID), tonumber(count) or 0
		if id and n > 0 then
			RDB:Execute(handle, format(
				'INSERT OR REPLACE INTO alt_items(realm,name,slot,item_id,count) VALUES(%s,%s,%s,%d,%d);',
				SqlQuote(realm), SqlQuote(name), SqlQuote(slot), id, n))
		end
	end
	RDB:Execute(handle, format(
		'INSERT OR REPLACE INTO alt_meta(realm,name,slot,updated) VALUES(%s,%s,%s,%d);',
		SqlQuote(realm), SqlQuote(name), SqlQuote(slot), time()))
	RDB:Execute(handle, 'COMMIT;')
	return true
end

local function FlushHDB()
	flushTimer = nil
	if not (dirty.equip or dirty.bag or dirty.bank or dirty.mail) then return end
	local ch = CharStore()
	if not ch then return end
	local realm, name = CharKey()
	if dirty.equip then PushSlot(realm, name, 'equip', ch.equip); dirty.equip = false end
	if dirty.bag then PushSlot(realm, name, 'bag', ch.bag); dirty.bag = false end
	if dirty.bank then PushSlot(realm, name, 'bank', ch.bank); dirty.bank = false end
	if dirty.mail then PushSlot(realm, name, 'mail', ch.mail); dirty.mail = false end
end

local function MarkDirty(slot)
	dirty[slot] = true
	if flushTimer then
		flushTimer:Cancel()
		flushTimer = nil
	end
	if C_Timer and C_Timer.NewTimer then
		flushTimer = C_Timer.NewTimer(HDB_DEBOUNCE, FlushHDB)
	elseif C_Timer and C_Timer.After then
		C_Timer.After(HDB_DEBOUNCE, FlushHDB)
	else
		FlushHDB()
	end
end

local function PushCurrent(ch)
	local realm, name = CharKey()
	if not ch then return end
	PushSlot(realm, name, 'equip', ch.equip)
	PushSlot(realm, name, 'bag', ch.bag)
	PushSlot(realm, name, 'bank', ch.bank)
	PushSlot(realm, name, 'mail', ch.mail)
	dirty.equip, dirty.bag, dirty.bank, dirty.mail = false, false, false, false
	if flushTimer then flushTimer:Cancel(); flushTimer = nil end
end

local function TouchRev(ch, slot)
	ch.rev = ch.rev or {}
	ch.rev[slot] = time()
end

-- alt_meta.updated is the snapshot clock. Replace other characters' slots
-- (wipe first) so items that left bags/mail/bank disappear. Self stays live.
local function PullRealmIntoSV(realm)
	if not HDBReady() then return end
	local root = DB()
	if not root then return end
	root.chars[realm] = root.chars[realm] or {}
	local _, me = CharKey()
	local meta = RDB:Query(handle, format(
		'SELECT name, slot, updated FROM alt_meta WHERE realm=%s;', SqlQuote(realm)))
	local rows = RDB:Query(handle, format(
		'SELECT name, slot, item_id, count FROM alt_items WHERE realm=%s;', SqlQuote(realm)))
	if type(meta) ~= 'table' then return end

	local buckets = {}
	if type(rows) == 'table' then
		for i = 1, #rows do
			local r = rows[i]
			local charName, slot = r.name or r[1], r.slot or r[2]
			local itemID = tonumber(r.item_id or r[3])
			local count = tonumber(r.count or r[4]) or 0
			if charName and slot and itemID and count > 0 and charName ~= me then
				buckets[charName] = buckets[charName] or {}
				buckets[charName][slot] = buckets[charName][slot] or {}
				buckets[charName][slot][itemID] = count
			end
		end
	end

	for i = 1, #meta do
		local r = meta[i]
		local charName, slot = r.name or r[1], r.slot or r[2]
		local updated = tonumber(r.updated or r[3]) or 0
		if charName and slot and charName ~= me then
			local ch = root.chars[realm][charName]
			if not ch then
				ch = { equip = {}, bag = {}, bank = {}, mail = {}, updated = 0, rev = {} }
				root.chars[realm][charName] = ch
			end
			ch.rev = ch.rev or {}
			local prev = tonumber(ch.rev[slot]) or 0
			if updated >= prev then
				local fresh = {}
				local src = buckets[charName] and buckets[charName][slot]
				if src then
					for itemID, count in pairs(src) do fresh[itemID] = count end
				end
				ch[slot] = fresh
				ch.rev[slot] = updated
				if updated > (tonumber(ch.updated) or 0) then ch.updated = updated end
			end
		end
	end
end

function AI:ScanPlayerEquip()
	local ch = CharStore()
	if not ch then return end
	ScanEquip(ch.equip)
	ch.updated = time()
	TouchRev(ch, 'equip')
	MarkDirty('equip')
end

function AI:ScanPlayerBags()
	local ch = CharStore()
	if not ch then return end
	ScanBags(BAG_IDS, ch.bag)
	ch.updated = time()
	TouchRev(ch, 'bag')
	MarkDirty('bag')
end

function AI:ScanPlayerBank()
	local ch = CharStore()
	if not ch then return end
	ScanBags(BANK_IDS, ch.bank)
	ch.updated = time()
	TouchRev(ch, 'bank')
	MarkDirty('bank')
end

function AI:ScanPlayerBankAndBags()
	self:ScanPlayerBank()
	self:ScanPlayerBags()
end

function AI:ScanPlayerMail()
	local ch = CharStore()
	if not ch then return end
	wipe(ch.mail)
	local n = GetInboxNumItems and GetInboxNumItems() or 0
	local maxAtt = ATTACHMENTS_MAX_RECEIVE or 16
	for i = 1, n do
		local _, _, _, _, _, _, _, hasItem = GetInboxHeaderInfo(i)
		local attCount = tonumber(hasItem) or (hasItem and maxAtt) or 0
		-- Cap to real attachments when hasItem is a count (1.12 / some Classic builds).
		if type(hasItem) == 'number' then attCount = hasItem end
		for j = 1, attCount do
			local name, itemID, texture, count = GetInboxItem(i, j)
			-- 1.14: name, itemID, texture, count | 1.12-style: name, texture, count
			if type(itemID) == 'string' and not tonumber(itemID) then
				count = tonumber(texture) or 0
				itemID = nil
			else
				itemID = tonumber(itemID)
				count = tonumber(count) or tonumber(texture) or 0
			end
			if (not itemID or itemID == 0) and GetInboxItemLink then
				itemID = ItemIDFromLink(GetInboxItemLink(i, j))
			end
			if itemID and itemID > 0 and count > 0 then
				ch.mail[itemID] = (ch.mail[itemID] or 0) + count
			end
		end
	end
	ch.updated = time()
	TouchRev(ch, 'mail')
	MarkDirty('mail')
end

local function TooltipItemID(tt)
	if not tt then return nil end
	local name, link
	if _G.TooltipUtil and TooltipUtil.GetDisplayedItem then
		name, link = TooltipUtil.GetDisplayedItem(tt)
	end
	if (not link) and tt.GetItem then
		name, link = tt:GetItem()
	end
	return ItemIDFromLink(link), name, link
end

local function BucketCount(bucket, itemID)
	if type(bucket) ~= 'table' or not itemID then return 0 end
	return tonumber(bucket[itemID]) or tonumber(bucket[tostring(itemID)]) or 0
end

local function CollectLines(itemID, realm)
	local map, lines, total = {}, {}, 0

	local function add(char, slot, count, overwrite)
		count = tonumber(count) or 0
		if count <= 0 or not char or not slot then return end
		local key = char .. '\0' .. slot
		if overwrite or not map[key] then
			map[key] = { char = char, slot = slot, count = count }
		end
	end

	local _, me = CharKey()
	local hdbOn = HDBReady()
	if hdbOn then
		local rows = RDB:Query(handle, format(
			'SELECT name, slot, count FROM alt_items WHERE realm=%s AND item_id=%d;',
			SqlQuote(realm), itemID))
		if type(rows) == 'table' then
			for i = 1, #rows do
				local r = rows[i]
				local charName = r.name or r[1]
				-- Self is drawn from live SV (scan). Other chars: HDB only,
				-- so a deleted stack does not linger from an older SV merge.
				if charName ~= me then
					add(charName, r.slot or r[2], r.count or r[3], false)
				end
			end
		end
	end

	local root = DB()
	local realmDB = root and root.chars and root.chars[realm]
	if realmDB then
		for charName, data in pairs(realmDB) do
			if type(data) == 'table' and (charName == me or not hdbOn) then
				for s = 1, #SLOT_ORDER do
					local slot = SLOT_ORDER[s]
					local count = BucketCount(data[slot], itemID)
					if count > 0 then
						add(charName, slot, count, true)
					end
				end
			end
		end
	end

	for _, row in pairs(map) do
		total = total + row.count
		lines[#lines + 1] = row
	end
	table.sort(lines, function(a, b)
		if a.char ~= b.char then return a.char < b.char end
		return a.slot < b.slot
	end)
	return lines, total
end

-- Used by ElvUI Tooltip to hide redundant Bags:/Bank: when we show per-char lines.
function AI:HasDetailLines(itemID)
	itemID = tonumber(itemID)
	if not itemID then return false end
	local root = DB()
	if not root or root.enabled == false then return false end
	local realm = E.myrealm or GetRealmName() or '?'
	local lines = CollectLines(itemID, realm)
	return lines and #lines > 0
end

local function AddCounts(tt)
	local root = DB()
	if not root or root.enabled == false then return end
	if not tt or (tt.IsForbidden and tt:IsForbidden()) then return end
	if tt.ravenAltInvShown then return end

	local itemID = TooltipItemID(tt)
	if not itemID then return end

	local realm = E.myrealm or GetRealmName() or '?'
	local lines, total = CollectLines(itemID, realm)
	if #lines == 0 then return end

	tt.ravenAltInvShown = true
	tt:AddLine(' ')
	for i = 1, #lines do
		local L = lines[i]
		tt:AddDoubleLine(
			L.char .. ' |cff556677[' .. L.slot .. ']|r',
			tostring(L.count),
			0.65, 0.75, 0.85,
			0.65, 0.75, 0.85
		)
	end
	tt:AddDoubleLine('Total:', tostring(total), 0, 0.8, 1, 0, 0.8, 1)
	if tt.Show then tt:Show() end
end

local function HookTooltip(tt)
	if not tt or tt.__ravenAltInvHooked then return end
	tt.__ravenAltInvHooked = true
	tt:HookScript('OnTooltipSetItem', AddCounts)
	tt:HookScript('OnTooltipCleared', function(t) t.ravenAltInvShown = nil end)
end

local function HookAllTooltips()
	HookTooltip(_G.GameTooltip)
	HookTooltip(_G.ItemRefTooltip)
	HookTooltip(_G.ShoppingTooltip1)
	HookTooltip(_G.ShoppingTooltip2)
end

function AI:OnBagUpdate()
	-- Bags only — never full bank rescan on BAG_UPDATE (was hitch with bank open).
	self:ScanPlayerBags()
end

function AI:OnEnteringWorld()
	HDBReady()
	local realm = E.myrealm or GetRealmName() or '?'
	PullRealmIntoSV(realm)
	self:ScanPlayerEquip()
	self:ScanPlayerBags()
	FlushHDB()
end

function AI:Initialize()
	HookAllTooltips()
	self:RegisterEvent('PLAYER_ENTERING_WORLD', 'OnEnteringWorld')
	self:RegisterEvent('PLAYER_EQUIPMENT_CHANGED', 'ScanPlayerEquip')
	self:RegisterEvent('BAG_UPDATE', 'OnBagUpdate')
	self:RegisterEvent('BANKFRAME_OPENED', 'ScanPlayerBankAndBags')
	self:RegisterEvent('BANKFRAME_CLOSED')
	self:RegisterEvent('PLAYERBANKSLOTS_CHANGED', 'ScanPlayerBank')
	self:RegisterEvent('MAIL_INBOX_UPDATE', 'ScanPlayerMail')
	self:RegisterEvent('MAIL_SEND_SUCCESS', 'OnMailSent')
	self:RegisterEvent('MAIL_CLOSED')
	self:RegisterEvent('PLAYER_LOGOUT', 'FlushNow')
end

function AI:OnMailSent()
	self:ScanPlayerBags()
	if _G.MailFrame and MailFrame:IsShown() then
		self:ScanPlayerMail()
	end
	self:FlushNow()
end

function AI:FlushNow()
	if flushTimer then flushTimer:Cancel(); flushTimer = nil end
	FlushHDB()
end

function AI:BANKFRAME_CLOSED()
	self:FlushNow()
end

function AI:MAIL_CLOSED()
	self:FlushNow()
end

E:RegisterModule(AI:GetName())

SLASH_RAVENALTINV1 = '/ravaltinv'
SlashCmdList.RAVENALTINV = function(msg)
	msg = strtrim(tostring(msg or ''):lower())
	local root = DB()
	if not root then
		E:Print('AltInventory: ElvUI global DB not ready')
		return
	end
	if msg == 'off' then
		root.enabled = false
		E:Print('AltInventory: off')
	elseif msg == 'on' then
		root.enabled = true
		E:Print('AltInventory: on')
	elseif msg == 'hdb off' then
		root.hdb = false
		hdbReady, handle = false, nil
		E:Print('AltInventory: HDB mirror off (SV only)')
	elseif msg == 'hdb on' then
		root.hdb = true
		E:Print('AltInventory: HDB mirror ' .. (HDBReady() and 'ok' or 'gate missing'))
	elseif msg == 'push' then
		PushCurrent(CharStore())
		E:Print('AltInventory: pushed ' .. (HDBReady() and 'ok' or 'HDB missing'))
	elseif msg == 'pull' then
		local realm = E.myrealm or GetRealmName() or '?'
		PullRealmIntoSV(realm)
		E:Print('AltInventory: pulled realm from HDB')
	elseif msg == 'scan' then
		AI:ScanPlayerEquip()
		AI:ScanPlayerBags()
		if _G.BankFrame and BankFrame:IsShown() then AI:ScanPlayerBank() end
		if _G.MailFrame and MailFrame:IsShown() then AI:ScanPlayerMail() end
		AI:FlushNow()
		E:Print('AltInventory: scanned + flushed')
	elseif msg == 'clear' then
		local realm, name = CharKey()
		if root.chars and root.chars[realm] then
			root.chars[realm][name] = nil
		end
		E:Print('AltInventory: cleared this character (SV)')
	else
		E:Print('AltInventory: /ravaltinv on|off|scan|push|pull|hdb on|hdb off|clear')
	end
end
