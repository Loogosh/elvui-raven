local E, _, V, P, G = unpack(ElvUI)
local C, L = unpack(E.Config)
local ACH = E.Libs.ACH

local st = E:GetModule('SwingTimer', true)

local function refresh()
	if st then st:Refresh() end
end

E.Options.args.swingtimer = ACH:Group('Swing Timer', nil, 9, 'tab', function(info)
	return E.db.swingtimer[info[#info]]
end, function(info, value)
	E.db.swingtimer[info[#info]] = value
	refresh()
end)

local O = E.Options.args.swingtimer.args

O.desc = ACH:Description('Две полосы: MH (основная рука) и OH (оффхенд, если включён). Ranged (лук/жезл) идёт в MH. Крепятся к фрейму игрока; двигать — «Показать фиксаторы» → «Swing Timer».', 1)

O.enable = ACH:Toggle(L["Enable"], nil, 2)
O.showOH = ACH:Toggle('Offhand Bar', 'Показывать отдельную полосу оффхенда.', 3)
O.width = ACH:Range(L["Width"], nil, 4, { min = 80, max = 500, step = 1 })
O.height = ACH:Range(L["Height"], nil, 5, { min = 4, max = 40, step = 1 })
O.fontSize = ACH:Range(L["Font Size"], nil, 6, { min = 6, max = 24, step = 1 })

O.color = ACH:Color('Main Hand Color', nil, 7, false, nil, function()
	local c = E.db.swingtimer.color
	return c[1], c[2], c[3], 1
end, function(_, r, g, b)
	local c = E.db.swingtimer.color
	c[1], c[2], c[3] = r, g, b
	refresh()
end)

O.colorOH = ACH:Color('Offhand Color', nil, 8, false, nil, function()
	local c = E.db.swingtimer.colorOH
	return c[1], c[2], c[3], 1
end, function(_, r, g, b)
	local c = E.db.swingtimer.colorOH
	c[1], c[2], c[3] = r, g, b
	refresh()
end)

O.reset = ACH:Execute('Reset Position', nil, 9, function()
	local holder = E.CreatedMovers and E.CreatedMovers['SwingTimerMover']
	if holder and holder.mover and _G.ElvUF_Player then
		holder.mover:ClearAllPoints()
		holder.mover:SetPoint('BOTTOM', _G.ElvUF_Player, 'BOTTOM', 0, -6)
		E:SaveMoverPosition('SwingTimerMover')
	end
	E.db.swingtimer.xOffset, E.db.swingtimer.yOffset = 0, -6
	refresh()
end)
