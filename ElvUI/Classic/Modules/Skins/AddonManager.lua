local E, L, V, P, G = unpack(ElvUI)
local S = E:GetModule('Skins')

local _G = _G
local wipe = wipe
local ipairs = ipairs
local pairs = pairs
local GetNumAddOns = GetNumAddOns
local GetAddOnInfo = GetAddOnInfo
local GetAddOnEnableState = GetAddOnEnableState
local IsAddOnLoadOnDemand = IsAddOnLoadOnDemand
local IsAddOnLoaded = IsAddOnLoaded
local EnableAddOn = EnableAddOn
local DisableAddOn = DisableAddOn
local UIDropDownMenu_GetSelectedValue = UIDropDownMenu_GetSelectedValue
local FauxScrollFrame_Update = FauxScrollFrame_Update

-- колонки: стрелка | чекбокс | название
local COL_ARROW = 2
local COL_CHECK = 18
local COL_NEST = 36

-- Дерево AddonList:
--   1) стрелка  2) название категории  3) вложенные аддоны (включая корневой)

local visibleList = {} -- {ty='header', name=, root=, count=} | {ty='addon', index=}
local parentOf = {}
local childCount = {}
local addonNames = {}
local childrenOf = {} -- parentName -> {addonIndex,...}
local groupBuiltFor = -1

local function collapsedDB()
	E.global.addonListCollapsed = E.global.addonListCollapsed or {}
	return E.global.addonListCollapsed
end

local function isGroupCollapsed(parentName, count)
	local db = collapsedDB()
	if db[parentName] ~= nil then
		return db[parentName]
	end
	return (count or 0) >= 2
end

local function setGroupCollapsed(parentName, collapsed)
	collapsedDB()[parentName] = collapsed and true or false
end

local function rebuildGroups()
	local num = GetNumAddOns() or 0
	if groupBuiltFor == num then return end
	groupBuiltFor = num

	wipe(parentOf)
	wipe(childCount)
	wipe(addonNames)
	wipe(childrenOf)

	for i = 1, num do
		addonNames[i] = GetAddOnInfo(i)
	end

	local function isChildName(name, parent)
		if not name or not parent or #parent < 3 or #name <= #parent then return false end
		if name:sub(1, #parent) ~= parent then return false end
		local nxt = name:sub(#parent + 1, #parent + 1)
		return nxt == '_' or nxt:match('%u') ~= nil
	end

	for i = 1, num do
		local name = addonNames[i]
		if name then
			local bestJ, bestLen = nil, 0
			for j = 1, num do
				if i ~= j and isChildName(name, addonNames[j]) then
					local parent = addonNames[j]
					if #parent > bestLen then
						bestJ, bestLen = j, #parent
					end
				end
			end
			if bestJ then
				parentOf[i] = bestJ
				local pn = addonNames[bestJ]
				childCount[pn] = (childCount[pn] or 0) + 1
				childrenOf[pn] = childrenOf[pn] or {}
				childrenOf[pn][#childrenOf[pn] + 1] = i
			end
		end
	end
end

local function rebuildVisible()
	rebuildGroups()
	wipe(visibleList)
	local num = GetNumAddOns() or 0

	for i = 1, num do
		if not parentOf[i] then
			local name = addonNames[i]
			local kids = childCount[name] or 0
			if kids > 0 then
				-- уровень 1–2: стрелка + категория
				visibleList[#visibleList + 1] = {
					ty = 'header',
					name = name,
					root = i,
					count = kids + 1, -- дети + сам корневой аддон
				}
				if not isGroupCollapsed(name, kids) then
					-- уровень 3: корневой аддон, затем модули
					visibleList[#visibleList + 1] = { ty = 'addon', index = i, nested = true }
					for _, ci in ipairs(childrenOf[name] or {}) do
						visibleList[#visibleList + 1] = { ty = 'addon', index = ci, nested = true }
					end
				end
			else
				visibleList[#visibleList + 1] = { ty = 'addon', index = i, nested = false }
			end
		end
	end

	local maxShown = _G.MAX_ADDONS_DISPLAYED or 19
	local maxOff = (#visibleList > maxShown) and (#visibleList - maxShown) or 0
	if (AddonList.offset or 0) > maxOff then
		AddonList.offset = maxOff
	end
	if (AddonList.offset or 0) < 0 then
		AddonList.offset = 0
	end
end

local function selectedCharacter()
	local character = UIDropDownMenu_GetSelectedValue(_G.AddonCharacterDropDown)
	if character == true then
		character = nil
	end
	return character
end

local function groupIndices(rootIndex)
	local name = addonNames[rootIndex]
	local list = { rootIndex }
	for _, ci in ipairs(childrenOf[name] or {}) do
		list[#list + 1] = ci
	end
	return list
end

-- 0 = все выкл, 1 = частично, 2 = все вкл
local function groupEnableState(rootIndex, character)
	local on, total = 0, 0
	for _, idx in ipairs(groupIndices(rootIndex)) do
		total = total + 1
		if (GetAddOnEnableState(character, idx) or 0) > 0 then
			on = on + 1
		end
	end
	if on == 0 then return 0 end
	if on == total then return 2 end
	return 1
end

local function setGroupEnabled(rootIndex, character, enable)
	for _, idx in ipairs(groupIndices(rootIndex)) do
		if enable then
			if character then EnableAddOn(idx, character) else EnableAddOn(idx) end
		else
			if character then DisableAddOn(idx, character) else DisableAddOn(idx) end
		end
	end
end

local function anyGroupExpanded()
	for name, count in pairs(childCount) do
		if count > 0 and not isGroupCollapsed(name, count) then
			return true
		end
	end
	return false
end

local function setAllGroupsCollapsed(collapsed)
	for name, count in pairs(childCount) do
		if count > 0 then
			setGroupCollapsed(name, collapsed)
		end
	end
end

local function ensureCollapseButton(entry)
	local btn = entry.RavenCollapse
	if not btn then
		btn = CreateFrame('Button', nil, entry)
		btn:SetSize(14, 14)
		btn:SetFrameLevel((entry:GetFrameLevel() or 1) + 8)
		btn:RegisterForClicks('LeftButtonUp')
		btn:SetScript('OnClick', function(self)
			if not self.parentName then return end
			local count = childCount[self.parentName] or 0
			setGroupCollapsed(self.parentName, not isGroupCollapsed(self.parentName, count))
			if _G.AddonList_Update then
				_G.AddonList_Update()
			end
		end)
		entry.RavenCollapse = btn
	end
	btn:ClearAllPoints()
	btn:SetPoint('LEFT', entry, 'LEFT', COL_ARROW, 0)
	return btn
end

local function setArrowCollapse(btn, collapsed)
	local tex = E.Media.Textures.ArrowRight
	btn:SetNormalTexture(tex)
	btn:SetPushedTexture(tex)
	btn:SetHighlightTexture(tex)
	local nt = btn:GetNormalTexture()
	if nt then
		nt:ClearAllPoints()
		nt:SetAllPoints()
		nt:SetVertexColor(1, 0.82, 0)
		if collapsed then
			nt:SetTexCoord(0, 1, 0, 1) -- ▶
		else
			-- ▼ (ArrowRight повёрнут через TexCoord)
			nt:SetTexCoord(0, 1, 1, 0)
			-- лучше ArrowUp вниз
			local up = E.Media.Textures.ArrowUp
			if up then
				btn:SetNormalTexture(up)
				btn:SetPushedTexture(up)
				nt = btn:GetNormalTexture()
				if nt then
					nt:ClearAllPoints()
					nt:SetAllPoints()
					nt:SetVertexColor(1, 0.82, 0)
					nt:SetTexCoord(0, 1, 1, 0) -- вниз
				end
			end
		end
	end
end

local function paintEntryTitle(entryTitle, text, enabled, loadable, reason, enabledForSome, isHeader)
	entryTitle:SetFontObject('ElvUIFontNormal')
	entryTitle:SetText(text or '')

	if isHeader then
		entryTitle:SetTextColor(1, 0.82, 0)
		return
	end

	if enabledForSome then
		entryTitle:SetTextColor(0.5, 0.5, 0.5)
	elseif enabled and (loadable or reason == 'DEP_DEMAND_LOADED' or reason == 'DEMAND_LOADED') then
		entryTitle:SetTextColor(0.9, 0.9, 0.9)
	elseif enabled and reason ~= 'DEP_DISABLED' then
		entryTitle:SetTextColor(1.0, 0.2, 0.2)
	else
		entryTitle:SetTextColor(0.3, 0.3, 0.3)
	end
end

function S:AddonList()
	if not (E.private.skins.blizzard.enable and E.private.skins.blizzard.addonManager) then return end

	local AddonList = _G.AddonList
	local maxShown = _G.MAX_ADDONS_DISPLAYED
	local AddonCharacterDropDown = _G.AddonCharacterDropDown
	local buttonHeight = _G.ADDON_BUTTON_HEIGHT or 16

	S:HandleFrame(AddonList, true)
	S:HandleButton(AddonList.EnableAllButton, true)
	S:HandleButton(AddonList.DisableAllButton, true)
	S:HandleButton(AddonList.OkayButton, true)
	S:HandleButton(AddonList.CancelButton, true)
	S:HandleDropDownBox(AddonCharacterDropDown, 165)
	S:HandleScrollBar(_G.AddonListScrollFrameScrollBar)
	S:HandleCheckBox(_G.AddonListForceLoad)

	_G.AddonListForceLoad:Size(26, 26)

	S:HandleFrame(_G.AddonListScrollFrame, true, nil, -14, 0, 0, -1)

	for i = 1, maxShown do
		local checkbox = _G['AddonListEntry'..i..'Enabled']
		S:HandleCheckBox(checkbox, nil, nil, true)
		S:HandleButton(_G['AddonListEntry'..i].LoadAddonButton)

		-- чекбокс группы: вкл/выкл все модули (не зовём Blizzard EnableAddOn(0))
		if not checkbox._ravenGroupHook then
			checkbox._ravenGroupHook = true
			local orig = checkbox:GetScript('OnClick')
			checkbox:SetScript('OnClick', function(self, button)
				local entry = self:GetParent()
				if entry and entry.ravenIsHeader and entry.ravenHeaderRoot then
					local character = selectedCharacter()
					setGroupEnabled(entry.ravenHeaderRoot, character, self:GetChecked() and true or false)
					if _G.AddonList_Update then
						_G.AddonList_Update()
					end
					return
				end
				if orig then orig(self, button) end
			end)
		end
	end

	-- общая стрелка свернуть/развернуть все группы
	if not AddonList.RavenCollapseAll then
		local allBtn = CreateFrame('Button', 'RavenAddonCollapseAll', AddonList)
		allBtn:SetSize(16, 16)
		allBtn:SetPoint('TOPLEFT', _G.AddonListScrollFrame, 'TOPLEFT', -2, 18)
		allBtn:SetFrameLevel((AddonList:GetFrameLevel() or 1) + 10)
		allBtn:RegisterForClicks('LeftButtonUp')
		allBtn:SetScript('OnClick', function()
			rebuildGroups()
			setAllGroupsCollapsed(anyGroupExpanded())
			if _G.AddonList_Update then
				_G.AddonList_Update()
			end
		end)
		allBtn:SetScript('OnEnter', function(self)
			GameTooltip:SetOwner(self, 'ANCHOR_RIGHT')
			GameTooltip:AddLine(anyGroupExpanded() and 'Collapse All' or 'Expand All')
			GameTooltip:Show()
		end)
		allBtn:SetScript('OnLeave', function() GameTooltip:Hide() end)
		AddonList.RavenCollapseAll = allBtn
	end

	local function paintCollapseAll()
		local allBtn = AddonList.RavenCollapseAll
		if not allBtn then return end
		rebuildGroups()
		-- все свёрнуты → ▶ (развернуть); есть раскрытые → ▼ (свернуть)
		setArrowCollapse(allBtn, not anyGroupExpanded())
	end

	_G.AddonList_Update = function()
		rebuildVisible()
		local numEntrys = #visibleList
		local character = selectedCharacter()
		local offset = AddonList.offset or 0
		paintCollapseAll()

		for i = 1, maxShown do
			local listIndex = offset + i
			local entry = _G['AddonListEntry'..i]
			local collapse = ensureCollapseButton(entry)
			local entryTitle = _G['AddonListEntry'..i..'Title']
			local checkbox = _G['AddonListEntry'..i..'Enabled']
			local statusString = entry.Status or _G['AddonListEntry'..i..'Status']
			local securityIcon = _G['AddonListEntry'..i..'SecurityIcon']
			local securityFrame = _G['AddonListEntry'..i..'Security']

			if securityFrame then securityFrame:Hide() end
			if securityIcon then securityIcon:Hide() end

			if listIndex > numEntrys then
				entry:Hide()
				collapse:Hide()
			else
				local row = visibleList[listIndex]
				entryTitle:SetFontObject('ElvUIFontNormal')
				if entry.Reload then
					entry.Reload:SetFontObject('ElvUIFontSmall')
					entry.Reload:SetTextColor(1.0, 0.3, 0.3)
				end
				if entry.LoadAddonButton and entry.LoadAddonButton.Text then
					entry.LoadAddonButton.Text:SetFontObject('ElvUIFontSmall')
				end

				if row.ty == 'header' then
					-- стрелка левее + бокс вкл/выкл всей группы + название
					local collapsed = isGroupCollapsed(row.name, childCount[row.name] or 0)
					collapse.parentName = row.name
					collapse:Show()
					setArrowCollapse(collapse, collapsed)

					local label = row.name
					local _, title = GetAddOnInfo(row.root)
					if title and title ~= '' then
						label = E:StripString(title, true) or row.name
					end
					if collapsed then
						label = label .. ' |cff888888(' .. row.count .. ')|r'
					end

					local gstate = groupEnableState(row.root, character)
					checkbox:Show()
					checkbox:ClearAllPoints()
					checkbox:SetPoint('LEFT', entry, 'LEFT', COL_CHECK, 0)
					checkbox:SetChecked(gstate > 0)
					local checktex = checkbox:GetCheckedTexture()
					if checktex then
						if gstate == 1 then
							checktex:SetVertexColor(0.5, 0.5, 0.5)
							checktex:SetDesaturated(false)
							checktex:Show()
						elseif gstate == 0 then
							checktex:Hide()
						else
							checktex:SetVertexColor(1, 1, 1)
							checktex:SetDesaturated(false)
							checktex:Show()
						end
					end

					entryTitle:ClearAllPoints()
					entryTitle:SetPoint('LEFT', checkbox, 'RIGHT', 4, 0)
					paintEntryTitle(entryTitle, label, true, true, nil, false, true)

					if statusString then
						statusString:SetText('')
					end
					if AddonList_SetStatus then
						AddonList_SetStatus(entry, false, true, false)
					end

					entry:SetID(0)
					entry.ravenHeaderRoot = row.root
					entry.ravenIsHeader = true
					entry:Show()
				else
					local addonIndex = row.index
					local name, title, _, loadable, reason = GetAddOnInfo(addonIndex)
					local checkall
					if character ~= nil then
						checkall = GetAddOnEnableState(nil, addonIndex)
					end
					local checkstate = GetAddOnEnableState(character, addonIndex)
					local enabled = checkstate > 0
					local enabledForSome = not character and checkstate == 1

					collapse:Hide()
					collapse.parentName = nil
					checkbox:Show()
					checkbox:ClearAllPoints()
					entryTitle:ClearAllPoints()

					if row.nested then
						checkbox:SetPoint('LEFT', entry, 'LEFT', COL_NEST, 0)
					else
						-- одиночные — в колонке чекбокса (без стрелки)
						checkbox:SetPoint('LEFT', entry, 'LEFT', COL_CHECK, 0)
					end
					entryTitle:SetPoint('LEFT', checkbox, 'RIGHT', 4, 0)

					local displayTitle = title or name
					if (not enabled or enabledForSome or reason == 'DEP_DISABLED') and displayTitle then
						displayTitle = E:StripString(displayTitle, true)
					end
					paintEntryTitle(entryTitle, displayTitle, enabled, loadable, reason, enabledForSome, false)

					if statusString then
						statusString:SetFontObject('ElvUIFontSmall')
						statusString:SetText((not enabled and reason and _G['ADDON_'..reason]) or '')
						if not enabled or enabledForSome then
							statusString:SetTextColor(0.4, 0.4, 0.4)
						else
							statusString:SetTextColor(0.7, 0.7, 0.7)
						end
					end

					checkbox:SetChecked(enabled)
					local checktex = checkbox:GetCheckedTexture()
					if checktex then
						if not enabled and checkall == 1 then
							checktex:SetVertexColor(0.3, 0.3, 0.3)
							checktex:SetDesaturated(false)
							checktex:Show()
						elseif checkstate == 0 then
							checktex:Hide()
						else
							checktex:SetVertexColor(1, 1, 1)
							checktex:SetDesaturated(false)
							checktex:Show()
						end
					end

					if AddonList_SetStatus then
						local startEnabled = AddonList.startStatus and AddonList.startStatus[addonIndex]
						if enabled ~= startEnabled and reason ~= 'DEP_DISABLED' then
							if enabled then
								local lod = IsAddOnLoadOnDemand(addonIndex) and not IsAddOnLoaded(addonIndex)
								AddonList_SetStatus(entry, lod, false, not lod)
							else
								AddonList_SetStatus(entry, false, false, true)
							end
						else
							AddonList_SetStatus(entry, false, true, false)
						end
					end

					entry:SetID(addonIndex)
					entry.ravenIsHeader = nil
					entry.ravenHeaderRoot = nil
					entry:Show()
				end
			end
		end

		FauxScrollFrame_Update(_G.AddonListScrollFrame, numEntrys, maxShown, buttonHeight)

		-- Stock: Okay → Reload UI when any addon enable state changed (or out-of-date toggle).
		local okay = AddonList.OkayButton or _G.AddonListOkayButton
		if okay and okay.SetText then
			local changed = false
			if type(_G.AddonList_HasAnyChanged) == 'function' then
				changed = _G.AddonList_HasAnyChanged() and true or false
			end
			if changed then
				okay:SetText(_G.RELOADUI or 'Reload')
				AddonList.shouldReload = true
			else
				okay:SetText(_G.OKAY or 'Okay')
				AddonList.shouldReload = false
			end
		end
	end

	AddonList:HookScript('OnShow', function()
		groupBuiltFor = -1
		if _G.AddonList_Update then
			_G.AddonList_Update()
		end
	end)
end

S:AddCallback('AddonList')
