-- ElvUI :: Raven world map — полётки, корабли/дирижабли, данжи/рейды/WB, тумана
-- Данные: RavenMapData.lua (CinderMap Sea+Fog), RavenMapInstances.lua (Atlas-CFM markers).
local E, L, V, P, G = unpack(ElvUI)
local M = E:GetModule('WorldMap')

local _G = _G
local pairs, ipairs = pairs, ipairs
local wipe = wipe
local floor, ceil, min, max = math.floor, math.ceil, math.min, math.max
local format = string.format
local CreateFrame = CreateFrame
local hooksecurefunc = hooksecurefunc
local UnitFactionGroup = UnitFactionGroup
local GameTooltip = GameTooltip
local GameTooltip_Hide = GameTooltip_Hide
local C_Map = C_Map
local C_MapExplorationInfo = C_MapExplorationInfo
local C_TaxiMap = C_TaxiMap
local CreateVector2D = CreateVector2D

local KIND_BOAT, KIND_ZEP, KIND_CANOE = 1, 2, 3
local ART_W, ART_H = 1002, 668
local MEDIA = 'Interface\\AddOns\\ElvUI\\Core\\Media\\Maps\\'
-- Dock pins + overlays: BLP2/DXT5 (same as Atlas CFM). PNG/TGA custom → neon-green on Raven.
local TEX_ZEPP = MEDIA .. 'zepp'
local TEX_BOAT = MEDIA .. 'boat'
local TEX_DUNGEON = MEDIA .. 'dungeon'
local TEX_RAID = MEDIA .. 'raid'
local TEX_WORLDBOSS = MEDIA .. 'worldboss'
local INST_TEX = {
	dungeon = TEX_DUNGEON,
	raid = TEX_RAID,
	worldboss = TEX_WORLDBOSS,
}
local INST_KIND_LABEL = {
	dungeon = { 'Dungeon', 'Данж' },
	raid = { 'Raid', 'Рейд' },
	worldboss = { 'World Boss', 'Мировой босс' },
}
-- Overlays: 2048² BLP with art in top-left 2004×1336 (POT canvas).
local MAP_ART_W, MAP_ART_H, MAP_POT = 2004, 1336, 2048
local MAP_U = MAP_ART_W / MAP_POT
local MAP_V = MAP_ART_H / MAP_POT
local TEX_FP = {
	Alliance = { [0] = MEDIA .. 'FPAllianceEast', [1] = MEDIA .. 'FPAllianceWest' },
	Horde = { [0] = MEDIA .. 'FPHordeEast', [1] = MEDIA .. 'FPHordeWest' },
}
local TEX_TRANSPORT = MEDIA .. 'TransportRoutes'

local function setMapOverlayTexture(tex, path)
	if not tex then return end
	tex:SetTexture(nil)
	tex:SetTexture(path)
	-- Crop POT padding so parchment fills the overlay frame.
	tex:SetTexCoord(0, MAP_U, 0, MAP_V)
end
local FAC_NAME = { [1] = 'Horde', [2] = 'Alliance' }

-- Faction tint: Horde red, Alliance blue, Neutral yellow
local FAC_COLOR = {
	[0] = { 1.00, 0.85, 0.15 },
	[1] = { 1.00, 0.18, 0.18 },
	[2] = { 0.25, 0.50, 1.00 },
}
local FAC_ATLAS = {
	[0] = 'TaxiNode_Neutral',
	[1] = 'TaxiNode_Horde',
	[2] = 'TaxiNode_Alliance',
}

local db
local revealLayer
local transportPins = {}
local flightPins = {}
local instancePins = {}
local overlay
local overlayMode -- nil | 'flight' | 'ships'
local questIconsHidden = false
-- When viewing a dungeon/raid interior map opened from a pin.
local instanceReturnMap -- uiMapID to restore on Back / right-click
-- SetMapID fires OnMapChanged before GetMapID updates → don't wipe return mid-open.
local suppressInstanceReturnClear = false

local function data()
	return _G.ElvRavenMapData
end

local function instances()
	return _G.ElvRavenMapInstances
end

local function instanceUiMaps()
	return _G.ElvRavenMapInstanceUiMaps
end

local function conf()
	db = db or E.global.general.ravenWorldMap
	return db
end

local function T(en, ru)
	if E.locale == 'ruRU' then return ru end
	return en
end

local function nodeFaction(info)
	if not info then return 0 end
	local fac = info.faction
	if fac == 0 or fac == 1 or fac == 2 then return fac end
	local atlas = info.atlasName
	if type(atlas) == 'string' then
		if atlas:find('Horde', 1, true) then return 1 end
		if atlas:find('Alliance', 1, true) then return 2 end
	end
	return 0
end

local MAP_CONTINENT = (Enum and Enum.UIMapType and Enum.UIMapType.Continent) or 2
local MAP_ZONE = (Enum and Enum.UIMapType and Enum.UIMapType.Zone) or 3

local function continentMapID(mapID)
	local id = mapID
	for _ = 1, 8 do
		if not id then return end
		if id == 1414 or id == 1415 then return id end
		local info = C_Map.GetMapInfo(id)
		if not info then return end
		if info.mapType == MAP_CONTINENT then return id end
		id = info.parentMapID
	end
end

local function fpSide(contMapID)
	return (contMapID == 1414) and 1 or 0
end

local function isContinentMap(mapID)
	if not mapID then return false end
	if mapID == 1414 or mapID == 1415 then return true end
	local info = C_Map.GetMapInfo(mapID)
	return info and info.mapType == MAP_CONTINENT
end

-- Dive from continent coords into the child zone map (flight overlay only from zones).
local function openZoneAtMapPos(mapID, nx, ny)
	if not (mapID and nx and ny and C_Map.GetMapInfoAtPosition) then return false end
	local info = C_Map.GetMapInfoAtPosition(mapID, nx, ny)
	local zoneID = (type(info) == 'number' and info) or (info and info.mapID)
	if not zoneID or zoneID == mapID then return false end
	local zinfo = C_Map.GetMapInfo(zoneID)
	if not (zinfo and zinfo.mapType and zinfo.mapType >= MAP_ZONE) then return false end
	local map = _G.WorldMapFrame
	if map and map.SetMapID then
		map:SetMapID(zoneID)
		return true
	end
	return false
end

-- Raven GetTaxiNodesForMap(zone) dumps whole continent; project via continent rect.
local function inMapUnit(x, y)
	return x and y and x >= -0.02 and x <= 1.02 and y >= -0.02 and y <= 1.02
end

local function placeOnCanvas(pin, canvas, nx, ny)
	pin:SetParent(canvas)
	pin:ClearAllPoints()
	local cw, ch = canvas:GetWidth(), canvas:GetHeight()
	pin:SetPoint('CENTER', canvas, 'TOPLEFT', nx * cw, -ny * ch)
	pin.nx, pin.ny = nx, ny
end

-- Zone-local 0..1 → view map 0..1 (continent / parent / same zone).
local function zoneXYToView(zoneMapID, zx, zy, viewMapID)
	if not (zoneMapID and zx and zy and viewMapID) then return end
	if zoneMapID == viewMapID then return zx, zy end
	if not (C_Map and C_Map.GetMapRectOnMap) then return end
	local minX, maxX, minY, maxY = C_Map.GetMapRectOnMap(zoneMapID, viewMapID)
	if not (minX and maxX and (maxX - minX) ~= 0 and (maxY - minY) ~= 0) then return end
	return minX + zx * (maxX - minX), minY + zy * (maxY - minY)
end

-- Returns iterator of {node, x, y} in 0..1 for the opened uiMap.
local function taxiNodesOnMap(mapID)
	local info = C_Map.GetMapInfo(mapID)
	if not (info and C_TaxiMap and C_TaxiMap.GetTaxiNodesForMap) then return end
	local cont = continentMapID(mapID)
	local useCont = cont and info.mapType == MAP_ZONE
	local srcID = useCont and cont or mapID
	local nodes = C_TaxiMap.GetTaxiNodesForMap(srcID)
	if not nodes then return end

	local minX, maxX, minY, maxY
	if useCont and C_Map.GetMapRectOnMap then
		minX, maxX, minY, maxY = C_Map.GetMapRectOnMap(mapID, cont)
	end
	local canProject = minX and maxX and (maxX - minX) ~= 0 and (maxY - minY) ~= 0

	local out = {}
	for _, node in ipairs(nodes) do
		local pos = node.position
		if pos and pos.x and pos.y then
			local x, y = pos.x, pos.y
			if canProject then
				x = (pos.x - minX) / (maxX - minX)
				y = (pos.y - minY) / (maxY - minY)
			end
			if inMapUnit(x, y) then
				out[#out + 1] = { node = node, x = x, y = y }
			end
		end
	end
	return out
end

-- ---------------------------------------------------------------------------
-- Reveal unexplored
-- ---------------------------------------------------------------------------
local function clearReveal()
	if not revealLayer then return end
	local texs = revealLayer.textures
	if texs then
		for i = 1, #texs do
			texs[i]:Hide()
			texs[i]:SetTexture(nil)
			texs[i]._inUse = false
		end
	end
	revealLayer:Hide()
end

local function acquireRevealTex(layer)
	layer.textures = layer.textures or {}
	local t = layer.textures
	for i = 1, #t do
		if not t[i]._inUse then
			t[i]._inUse = true
			return t[i]
		end
	end
	local tex = layer:CreateTexture(nil, 'ARTWORK', nil, 2)
	tex._inUse = true
	t[#t + 1] = tex
	return tex
end

-- Vanilla overlay tiles: last col/row live in power-of-two files (Fog.Tiles).
local function potSize(need)
	local n = 16
	while n < need do n = n * 2 end
	return n
end

local function paintOverlayPiece(layer, dir, name, ox, oy, w, h, xScale, yScale, xBase, yBase)
	local cols = max(1, ceil(w / 256))
	local rows = max(1, ceil(h / 256))
	local idx = 1
	for row = 0, rows - 1 do
		for col = 0, cols - 1 do
			local tw = min(256, w - col * 256)
			local th = min(256, h - row * 256)
			if tw > 0 and th > 0 then
				local fw = (col == cols - 1) and potSize(tw) or 256
				local fh = (row == rows - 1) and potSize(th) or 256
				local tex = acquireRevealTex(layer)
				tex:SetTexture(format('Interface\\WorldMap\\%s\\%s%d', dir, name, idx))
				tex:ClearAllPoints()
				tex:SetSize(tw * xScale, th * yScale)
				tex:SetPoint('TOPLEFT', layer, 'TOPLEFT',
					xBase + (ox + col * 256) * xScale,
					-(yBase + (oy + row * 256) * yScale))
				tex:SetTexCoord(0, tw / fw, 0, th / fh)
				tex:SetVertexColor(1, 1, 1, 1)
				tex:Show()
				idx = idx + 1
			end
		end
	end
end

local function paintZoneOverlays(layer, zone, zoneMapID, viewMapID, cw, ch)
	local minX, maxX, minY, maxY
	if zoneMapID == viewMapID then
		minX, maxX, minY, maxY = 0, 1, 0, 1
	else
		minX, maxX, minY, maxY = C_Map.GetMapRectOnMap(zoneMapID, viewMapID)
		if not minX then return end
	end
	local rw, rh = maxX - minX, maxY - minY
	if rw == 0 or rh == 0 then return end

	local D = data()
	local artW, artH = (D and D.artW) or ART_W, (D and D.artH) or ART_H
	-- map zone art px → canvas px
	local xScale = rw * cw / artW
	local yScale = rh * ch / artH
	local xBase = minX * cw
	local yBase = minY * ch

	-- skip already-explored pieces (zone's own exploration, even when stitched onto continent)
	local explored = {}
	local list = C_MapExplorationInfo and C_MapExplorationInfo.GetExploredMapTextures(zoneMapID)
	if list then
		for _, e in ipairs(list) do
			explored[floor(e.offsetX or 0) .. ':' .. floor(e.offsetY or 0)] = true
		end
	end

	for _, p in ipairs(zone.pieces) do
		local name, w, h, ox, oy = p[1], p[2], p[3], p[4], p[5]
		local key = floor(ox) .. ':' .. floor(oy)
		if not explored[key] then
			paintOverlayPiece(layer, zone.dir, name, ox, oy, w, h, xScale, yScale, xBase, yBase)
		end
	end
end

function M:RavenMap_RefreshReveal()
	clearReveal()
	local c = conf()
	if not (c and c.revealUnexplored) then return end
	local D = data()
	if not (D and D.overlays) then return end

	local map = _G.WorldMapFrame
	if not (map and map:IsShown()) then return end
	local mapID = map:GetMapID()
	local canvas = map:GetCanvas()
	if not (mapID and canvas) then return end

	if not revealLayer then
		revealLayer = CreateFrame('Frame', 'ElvUI_RavenMapReveal', canvas)
		revealLayer:EnableMouse(false)
		revealLayer.textures = {}
	end
	revealLayer:SetParent(canvas)
	revealLayer:SetAllPoints(canvas)
	revealLayer:Show()
	revealLayer:SetFrameLevel((canvas:GetFrameLevel() or 0) + 15)

	for i = 1, #revealLayer.textures do
		revealLayer.textures[i]._inUse = false
		revealLayer.textures[i]:Hide()
	end

	-- Only zone maps: continent must stay stylized parchment (no zone-stitch "detailed" look).
	local zone = D.overlays[mapID]
	if not (zone and zone.pieces) then return end
	local info = C_Map.GetMapInfo(mapID)
	if info and info.mapType == MAP_CONTINENT then return end

	local cw, ch = canvas:GetSize()
	paintZoneOverlays(revealLayer, zone, mapID, mapID, cw, ch)
end

-- ---------------------------------------------------------------------------
-- In-map flight / ships overlay (hi-res MPQ maps)
-- ---------------------------------------------------------------------------
local function ensureOverlay()
	local map = _G.WorldMapFrame
	local host = map and (map.ScrollContainer or map)
	if not host then return end

	local f = overlay
	if not f then
		-- Named frame may already exist (hot-create / prior session residue).
		f = _G.ElvUI_RavenMapOverlay
		if not f then
			f = CreateFrame('Frame', 'ElvUI_RavenMapOverlay', host)
		end
		overlay = f
	end

	f:SetParent(host)
	f:SetAllPoints(host)
	f:EnableMouse(true)

	if not f.bg then
		f.bg = f:CreateTexture(nil, 'BACKGROUND')
		f.bg:SetAllPoints()
		f.bg:SetColorTexture(0.04, 0.04, 0.06, 0.94)
	end
	if not f.map then
		f.map = f:CreateTexture(nil, 'ARTWORK')
		f.map:SetPoint('TOPLEFT', 4, -26)
		f.map:SetPoint('BOTTOMRIGHT', -4, 4)
	end
	if not f.title then
		f.title = f:CreateFontString(nil, 'OVERLAY', 'GameFontNormal')
		f.title:SetPoint('TOP', 0, -6)
	end
	if not f.back then
		f.back = CreateFrame('Button', nil, f, 'UIPanelButtonTemplate')
		f.back:SetSize(100, 22)
		f.back:SetPoint('TOPLEFT', 6, -2)
		f.back:SetText(T('Back', 'Назад'))
		f.back:SetScript('OnClick', function()
			M:RavenMap_CloseOverlay()
		end)
	end
	if not f._ravenOverlayBound then
		f._ravenOverlayBound = true
		f:SetScript('OnMouseUp', function(_, button)
			if button == 'RightButton' then
				M:RavenMap_CloseOverlay()
			end
		end)
	end
	return f
end

function M:RavenMap_CloseOverlay()
	overlayMode = nil
	if overlay then overlay:Hide() end
	M:RavenMap_RefreshAll()
end

function M:RavenMap_OpenFlightOverlay(contMapID, faction)
	M:RavenMap_HideZonePlaque()
	local f = ensureOverlay()
	overlayMode = 'flight'
	local side = fpSide(contMapID or 1415)
	local facName = FAC_NAME[faction] or 'Alliance'
	local path = TEX_FP[facName] and TEX_FP[facName][side]
	setMapOverlayTexture(f.map, path)
	f.title:SetText((facName == 'Horde') and T('Horde flight map', 'Полёты Орды') or T('Alliance flight map', 'Полёты Альянса'))
	local host = _G.WorldMapFrame.ScrollContainer or _G.WorldMapFrame
	f:SetParent(host)
	f:SetAllPoints()
	f:SetFrameLevel((host:GetFrameLevel() or 0) + 80)
	f:Show()
	f:Raise()
	clearReveal()
	for _, pin in ipairs(flightPins) do pin:Hide() end
	for _, pin in ipairs(transportPins) do pin:Hide() end
end

function M:RavenMap_OpenShipsOverlay()
	M:RavenMap_HideZonePlaque()
	local f = ensureOverlay()
	overlayMode = 'ships'
	setMapOverlayTexture(f.map, TEX_TRANSPORT)
	f.title:SetText(T('Ships & Zeppelins', 'Корабли и дирижабли'))
	local host = _G.WorldMapFrame.ScrollContainer or _G.WorldMapFrame
	f:SetParent(host)
	f:SetAllPoints()
	f:SetFrameLevel((host:GetFrameLevel() or 0) + 80)
	f:Show()
	f:Raise()
	clearReveal()
	for _, pin in ipairs(flightPins) do pin:Hide() end
	for _, pin in ipairs(transportPins) do pin:Hide() end
end

-- ---------------------------------------------------------------------------
-- Flight pins (all factions). Only nodes with 0..1 map coords (Raven zone dump is wrong).
-- ---------------------------------------------------------------------------
local function wipeFlightPins()
	for _, pin in ipairs(flightPins) do
		pin:Hide()
		pin.node = nil
	end
end

local function getFlightPin(i)
	local pin = flightPins[i]
	if pin then return pin end
	local map = _G.WorldMapFrame
	local canvas = map and map:GetCanvas()
	pin = CreateFrame('Button', 'ElvUI_RavenFlightPin' .. i, canvas or map)
	pin:SetSize(16, 16)
	pin:RegisterForClicks('LeftButtonUp', 'RightButtonUp')
	pin.icon = pin:CreateTexture(nil, 'OVERLAY')
	pin.icon:SetAllPoints()
	pin:SetScript('OnEnter', function(self)
		if not self.node then return end
		GameTooltip:SetOwner(self, 'ANCHOR_RIGHT')
		local fac = nodeFaction(self.node)
		local col = FAC_COLOR[fac] or FAC_COLOR[0]
		GameTooltip:AddLine(self.node.name or '?', col[1], col[2], col[3])
		local tag = (fac == 1 and T('Horde', 'Орда')) or (fac == 2 and T('Alliance', 'Альянс')) or T('Neutral', 'Нейтрал')
		GameTooltip:AddLine(tag, 0.75, 0.75, 0.75)
		local mapID = _G.WorldMapFrame and _G.WorldMapFrame:GetMapID()
		if isContinentMap(mapID) then
			GameTooltip:AddLine(T('Click: open zone', 'Клик: открыть локацию'), 0.6, 0.8, 1)
		else
			GameTooltip:AddLine(T('Click: flight map', 'Клик: карта полётов'), 0.6, 0.8, 1)
		end
		GameTooltip:Show()
	end)
	pin:SetScript('OnLeave', GameTooltip_Hide)
	pin:SetScript('OnClick', function(self, button)
		if button == 'RightButton' then
			M:RavenMap_CloseOverlay()
			return
		end
		if overlayMode == 'flight' then
			M:RavenMap_CloseOverlay()
			return
		end
		local mapID = _G.WorldMapFrame:GetMapID()
		-- Continent view: only dive into the zone — never open the flight overlay here.
		if isContinentMap(mapID) then
			openZoneAtMapPos(mapID, self.nx, self.ny)
			return
		end
		local cont = continentMapID(mapID) or 1415
		M:RavenMap_OpenFlightOverlay(cont, nodeFaction(self.node))
	end)
	flightPins[i] = pin
	return pin
end

local function hideBlizzardFlightPins()
	local map = _G.WorldMapFrame
	if not map then return end
	for pin in map:EnumeratePinsByTemplate('FlightPointPinTemplate') do
		pin:Hide()
	end
end

function M:RavenMap_RefreshFlightPins()
	wipeFlightPins()
	if overlayMode then return end
	local c = conf()
	local map = _G.WorldMapFrame
	if not (map and map:IsShown()) then return end

	hideBlizzardFlightPins()
	if not (c and c.showFlights) then return end

	local mapID = map:GetMapID()
	local canvas = map:GetCanvas()
	if not (mapID and canvas) then return end

	local placed = taxiNodesOnMap(mapID)
	if not placed then return end

	local onContinent = isContinentMap(mapID)
	-- Continent 14; zone (current location) 16 — was 28, covered the map.
	local pinSize = onContinent and 14 or 16
	for n, entry in ipairs(placed) do
		local node = entry.node
		local pin = getFlightPin(n)
		placeOnCanvas(pin, canvas, entry.x, entry.y)
		pin.node = node
		local fac = nodeFaction(node)
		local atlas = node.atlasName or FAC_ATLAS[fac] or FAC_ATLAS[0]
		if pin.icon.SetAtlas then
			pcall(pin.icon.SetAtlas, pin.icon, atlas, true)
		end
		-- faction atlases already tinted; extra VertexColor made Alliance boots nearly invisible
		pin.icon:SetVertexColor(1, 1, 1)
		pin:SetSize(pinSize, pinSize)
		pin:SetFrameStrata('HIGH')
		pin:SetFrameLevel((canvas:GetFrameLevel() or 0) + 80)
		pin:Show()
	end
end

-- ---------------------------------------------------------------------------
-- Ship / zeppelin dock pins
-- ---------------------------------------------------------------------------
local function wipeTransportPins()
	for _, pin in ipairs(transportPins) do
		pin:Hide()
		pin.route = nil
	end
end

local function getTransportPin(i)
	local pin = transportPins[i]
	if pin then return pin end
	local map = _G.WorldMapFrame
	local canvas = map and map:GetCanvas()
	pin = CreateFrame('Button', 'ElvUI_RavenTransportPin' .. i, canvas or map)
	pin:SetSize(22, 22)
	pin:RegisterForClicks('LeftButtonUp', 'RightButtonUp')
	pin.icon = pin:CreateTexture(nil, 'ARTWORK')
	pin.icon:SetAllPoints()
	pin:SetScript('OnEnter', function(self)
		if not self.route then return end
		GameTooltip:SetOwner(self, 'ANCHOR_RIGHT')
		local r = self.route
		local kind = r[2]
		local title = (kind == KIND_ZEP and T('Zeppelin', 'Дирижабль'))
			or (kind == KIND_CANOE and T('Boat', 'Лодка'))
			or T('Ship', 'Корабль')
		GameTooltip:AddLine(title, 1, 0.82, 0)
		local ends = r[3]
		if ends then
			for _, e in ipairs(ends) do
				GameTooltip:AddLine(e[1], 1, 1, 1)
			end
		end
		GameTooltip:AddLine(T('Click: routes map', 'Клик: карта маршрутов'), 0.6, 0.8, 1)
		GameTooltip:Show()
	end)
	pin:SetScript('OnLeave', GameTooltip_Hide)
	pin:SetScript('OnClick', function(_, button)
		if button == 'RightButton' then
			M:RavenMap_CloseOverlay()
			return
		end
		if overlayMode == 'ships' then
			M:RavenMap_CloseOverlay()
			return
		end
		M:RavenMap_OpenShipsOverlay()
	end)
	transportPins[i] = pin
	return pin
end

local function worldToMapXY(continent, xNorth, yWest, uiMapID)
	if not (C_Map and C_Map.GetMapPosFromWorldPos and CreateVector2D) then return end
	local vec = CreateVector2D(xNorth, yWest)
	local ok, mapID, pos
	if uiMapID then
		ok, mapID, pos = pcall(C_Map.GetMapPosFromWorldPos, continent, vec, uiMapID)
	end
	if not ok or not pos then
		ok, mapID, pos = pcall(C_Map.GetMapPosFromWorldPos, continent, vec)
	end
	if not ok or not pos or not mapID then return end
	if mapID == uiMapID then
		return pos.x, pos.y
	end
	if uiMapID and C_Map.GetMapRectOnMap then
		local minX, maxX, minY, maxY = C_Map.GetMapRectOnMap(mapID, uiMapID)
		if minX and maxX and (maxX - minX) ~= 0 and (maxY - minY) ~= 0 then
			local x = minX + pos.x * (maxX - minX)
			local y = minY + pos.y * (maxY - minY)
			if x >= -0.05 and x <= 1.05 and y >= -0.05 and y <= 1.05 then
				return x, y
			end
		end
	end
end

function M:RavenMap_RefreshTransportPins()
	wipeTransportPins()
	if overlayMode then return end
	local c = conf()
	if not (c and c.showShips) then return end
	local D = data()
	if not (D and D.seaRoutes) then return end

	local map = _G.WorldMapFrame
	if not (map and map:IsShown()) then return end
	local mapID = map:GetMapID()
	local canvas = map:GetCanvas()
	if not (mapID and canvas) then return end

	local seen = {}
	local n = 0
	for _, route in ipairs(D.seaRoutes) do
		local kind = route[2]
		if not (kind == KIND_CANOE and not c.showCanoe) then
			local ends = route[3]
			if ends then
				for _, e in ipairs(ends) do
					local name, cont, xN, yW = e[1], e[2], e[3], e[4]
					local key = tostring(cont) .. ':' .. tostring(name) .. ':' .. tostring(kind)
					if not seen[key] then
						local mx, my = worldToMapXY(cont, xN, yW, mapID)
						if inMapUnit(mx, my) then
							seen[key] = true
							n = n + 1
							local pin = getTransportPin(n)
							placeOnCanvas(pin, canvas, mx, my)
							pin.route = route
							pin.dockName = name
							pin.icon:SetVertexColor(1, 1, 1)
							pin.icon:SetTexture(kind == KIND_ZEP and TEX_ZEPP or TEX_BOAT)
							pin:SetFrameLevel((canvas:GetFrameLevel() or 0) + 50)
							pin:Show()
						end
					end
				end
			end
		end
	end
end

-- ---------------------------------------------------------------------------
-- Dungeon / Raid / World Boss pins (Atlas-CFM MapMarkers)
-- ---------------------------------------------------------------------------
local function wipeInstancePins()
	for _, pin in ipairs(instancePins) do
		pin:Hide()
		pin.entry = nil
	end
end

local function logInstanceNav(msg)
	-- release: DLL file debug disabled
end

function M:RavenMap_CloseInstanceView()
	local map = _G.WorldMapFrame
	local btn = map and map.ElvRavenInstanceBack
	-- Prefer zone stored on the button / module (survives OnMapChanged races).
	local ret = (btn and btn.returnMap) or M._ravenInstanceReturn or instanceReturnMap
	ret = tonumber(ret)
	logInstanceNav(format('Back click ret=%s cur=%s', tostring(ret),
		tostring(map and map.GetMapID and map:GetMapID())))
	instanceReturnMap = nil
	M._ravenInstanceReturn = nil
	if btn then btn.returnMap = nil end
	M:RavenMap_UpdateInstanceBack()
	if ret and map and map.SetMapID and C_Map and C_Map.GetMapInfo(ret) then
		suppressInstanceReturnClear = true
		map:SetMapID(ret)
		suppressInstanceReturnClear = false
		-- If something bounced us away, force again next frame.
		if map:GetMapID() ~= ret and _G.C_Timer and _G.C_Timer.After then
			_G.C_Timer.After(0, function()
				if map:GetMapID() ~= ret then
					logInstanceNav(format('Back re-force SetMapID %s (was %s)',
						tostring(ret), tostring(map:GetMapID())))
					suppressInstanceReturnClear = true
					map:SetMapID(ret)
					suppressInstanceReturnClear = false
				end
				M:RavenMap_RefreshAll()
			end)
			return
		end
	else
		logInstanceNav(format('Back FAILED ret=%s info=%s',
			tostring(ret), tostring(ret and C_Map.GetMapInfo(ret))))
	end
	M:RavenMap_RefreshAll()
end

function M:RavenMap_OpenInstanceMap(uiMapID, returnMapID)
	local map = _G.WorldMapFrame
	if not (map and map.SetMapID and uiMapID and C_Map and C_Map.GetMapInfo(uiMapID)) then
		return false
	end
	-- returnMapID must be the entrance zone (not continent).
	returnMapID = tonumber(returnMapID)
	if returnMapID and isContinentMap(returnMapID) then
		-- Never store continent as Back target.
		returnMapID = nil
	end
	instanceReturnMap = returnMapID
	M._ravenInstanceReturn = returnMapID
	logInstanceNav(format('Open inst=%s returnZone=%s from=%s',
		tostring(uiMapID), tostring(returnMapID),
		tostring(map.GetMapID and map:GetMapID())))
	-- Close flight/ships overlay if it was up.
	if overlayMode then
		M:RavenMap_CloseOverlay()
	end
	suppressInstanceReturnClear = true
	map:SetMapID(uiMapID)
	suppressInstanceReturnClear = false
	-- Re-assert after SetMapID/OnMapChanged (can briefly see old mapID).
	instanceReturnMap = returnMapID or instanceReturnMap
	M._ravenInstanceReturn = instanceReturnMap
	M:RavenMap_UpdateInstanceBack()
	-- Pins hide on instance maps (no zone projection); still refresh title/controls.
	M:RavenMap_EnsureControls()
	M:RavenMap_EnsureTitle()
	M:RavenMap_UpdateTitle()
	wipeInstancePins()
	wipeFlightPins()
	wipeTransportPins()
	return true
end

function M:RavenMap_UpdateInstanceBack()
	local map = _G.WorldMapFrame
	if not map then return end
	local btn = map.ElvRavenInstanceBack
	if instanceReturnMap then
		if not btn then
			btn = CreateFrame('Button', 'ElvUI_RavenInstanceBack', map.BorderFrame or map, 'UIPanelButtonTemplate')
		btn:SetSize(140, 24)
		btn:SetText(T('Back to zone', '← Назад в зону'))
		map.ElvRavenInstanceBack = btn
		end
		-- Always rebind: hotload/old closures must not stick.
		btn:SetScript('OnClick', function()
			M:RavenMap_CloseInstanceView()
		end)
		btn.returnMap = instanceReturnMap or M._ravenInstanceReturn
		M._ravenInstanceReturn = btn.returnMap
		local sc = map.ScrollContainer or map
		btn:ClearAllPoints()
		-- Top-left of map, hard to miss.
		btn:SetPoint('TOPLEFT', sc, 'TOPLEFT', 8, -8)
		btn:SetFrameStrata('FULLSCREEN_DIALOG')
		btn:SetFrameLevel(((map.BorderFrame and map.BorderFrame:GetFrameLevel()) or 0) + 200)
		btn:Show()
	elseif btn then
		btn.returnMap = nil
		btn:Hide()
	end
end

local function openInstanceFromPin(entry)
	if not entry then return end
	local zoneID, kind, key = entry[1], entry[4], entry[5]
	local map = _G.WorldMapFrame
	local uiMaps = instanceUiMaps()
	local instID = uiMaps and key and uiMaps[key]
	-- Back всегда в зону входа пина (не в континент, даже если клик был с континента).
	local returnTo = zoneID
	if instID and C_Map.GetMapInfo(instID) then
		M:RavenMap_OpenInstanceMap(instID, returnTo)
		return
	end
	-- World bosses / unknown: dive into the outdoor zone of the pin.
	if zoneID and map and map.SetMapID and C_Map.GetMapInfo(zoneID) then
		if kind == 'worldboss' or not instID then
			map:SetMapID(zoneID)
			M:RavenMap_RefreshAll()
		end
	end
end

local function getInstancePin(i)
	local pin = instancePins[i]
	if pin then return pin end
	local map = _G.WorldMapFrame
	local canvas = map and map:GetCanvas()
	-- Named frames are reused by CreateFrame — scripts rebound in bindInstancePin.
	pin = _G['ElvUI_RavenInstancePin' .. i] or CreateFrame('Button', 'ElvUI_RavenInstancePin' .. i, canvas or map)
	pin:SetParent(canvas or map)
	pin:SetSize(18, 18)
	pin:EnableMouse(true)
	pin:RegisterForClicks('LeftButtonUp', 'RightButtonUp')
	if not pin.icon then
		pin.icon = pin:CreateTexture(nil, 'ARTWORK')
		pin.icon:SetAllPoints()
	end
	instancePins[i] = pin
	return pin
end

local function bindInstancePin(pin)
	pin:SetScript('OnEnter', function(self)
		local e = self.entry
		if not e then return end
		local kind = e[4]
		local title = e[6] or e[5] or '?'
		local info = e[7]
		local key = e[5]
		local kl = INST_KIND_LABEL[kind]
		local uiMaps = instanceUiMaps()
		local hasInterior = uiMaps and key and uiMaps[key] and C_Map.GetMapInfo(uiMaps[key])
		GameTooltip:SetOwner(self, 'ANCHOR_RIGHT')
		GameTooltip:AddLine(title, 1, 0.82, 0)
		if kl then
			GameTooltip:AddLine(T(kl[1], kl[2]), 0.7, 0.85, 1)
		end
		if info and info ~= '' then
			GameTooltip:AddLine(T('Level', 'Уровень') .. ': ' .. info, 1, 1, 0)
		end
		if hasInterior then
			GameTooltip:AddLine(T('Click: dungeon map', 'Клик: карта данжа/рейда'), 0.6, 0.8, 1)
		elseif kind == 'worldboss' then
			GameTooltip:AddLine(T('Click: zone map', 'Клик: карта зоны'), 0.6, 0.8, 1)
		end
		GameTooltip:Show()
	end)
	pin:SetScript('OnLeave', GameTooltip_Hide)
	pin:SetScript('OnClick', function(self, button)
		if button == 'RightButton' then return end
		GameTooltip:Hide()
		openInstanceFromPin(self.entry)
	end)
end

function M:RavenMap_RefreshInstancePins()
	wipeInstancePins()
	if overlayMode then return end
	-- Interior instance view: no outdoor pins.
	if instanceReturnMap then
		M:RavenMap_UpdateInstanceBack()
		return
	end
	local c = conf()
	if not c then return end
	local showD = c.showDungeons ~= false
	local showR = c.showRaids ~= false
	local showW = c.showWorldBosses ~= false
	if not (showD or showR or showW) then return end

	local list = instances()
	if not list then return end

	local map = _G.WorldMapFrame
	if not (map and map:IsShown()) then return end
	local mapID = map:GetMapID()
	local canvas = map:GetCanvas()
	if not (mapID and canvas) then return end

	local onContinent = isContinentMap(mapID)
	local pinSize = onContinent and 14 or 18
	local n = 0
	for _, e in ipairs(list) do
		local zoneID, zx, zy, kind = e[1], e[2], e[3], e[4]
		if (kind == 'dungeon' and showD)
			or (kind == 'raid' and showR)
			or (kind == 'worldboss' and showW) then
			local mx, my = zoneXYToView(zoneID, zx, zy, mapID)
			if inMapUnit(mx, my) then
				n = n + 1
				local pin = getInstancePin(n)
				placeOnCanvas(pin, canvas, mx, my)
				pin.entry = e
				bindInstancePin(pin) -- rebind every refresh (CreateFrame reuse keeps old scripts)
				pin.icon:SetTexture(INST_TEX[kind] or TEX_DUNGEON)
				pin.icon:SetVertexColor(1, 1, 1)
				pin:SetSize(pinSize, pinSize)
				pin:SetFrameStrata('HIGH')
				pin:SetFrameLevel((canvas:GetFrameLevel() or 0) + 70)
				pin:Show()
			end
		end
	end
	M:RavenMap_UpdateInstanceBack()
end

-- ---------------------------------------------------------------------------
-- Checkboxes inside map frame
-- ---------------------------------------------------------------------------
function M:RavenMap_EnsureControls()
	local map = _G.WorldMapFrame
	if not map then return end

	local holder = map.ElvRavenMapChecks
	if not holder then
		holder = CreateFrame('Frame', 'ElvUI_RavenMapChecks', map.BorderFrame or map)
		holder:SetHeight(24)
		map.ElvRavenMapChecks = holder

		local function addCheck(key, label, point, relPoint, ofx)
			local cb = CreateFrame('CheckButton', nil, holder, 'UICheckButtonTemplate')
			cb:SetSize(22, 22)
			cb:SetPoint(point, holder, relPoint, ofx, 0)
			local fs = cb:CreateFontString(nil, 'OVERLAY', 'GameFontNormalSmall')
			fs:SetPoint('LEFT', cb, 'RIGHT', -1, 1)
			fs:SetText(label)
			cb:SetScript('OnClick', function(self)
				conf()[key] = self:GetChecked() and true or false
				M:RavenMap_RefreshAll()
			end)
			cb.label = fs
			return cb
		end

		holder.flights = addCheck('showFlights', T('Flight points', 'Полётки'), 'LEFT', 'LEFT', 0)
		holder.ships = addCheck('showShips', T('Ships & Zeppelins', 'Корабли / дирижабли'), 'LEFT', 'LEFT', 105)
		holder.dungeons = addCheck('showDungeons', T('Dungeons', 'Данжи'), 'LEFT', 'LEFT', 250)
		holder.raids = addCheck('showRaids', T('Raids', 'Рейды'), 'LEFT', 'LEFT', 330)
		holder.worldBosses = addCheck('showWorldBosses', T('World bosses', 'Ворлд-боссы'), 'LEFT', 'LEFT', 410)
		-- Инвертированная галка: checked = иконки видны.
		-- addCheck выше уже создаёт её с ключом hideAllIcons; переопределяем клик/синк.
		-- (синк в OnShow правится ниже)
		holder.hideIcons = addCheck('hideAllIcons', T('Show icons', 'Показать иконки'), 'RIGHT', 'RIGHT', -320)
		holder.hideIcons:SetScript('OnClick', function(self)
			conf().hideAllIcons = not self:GetChecked()
			M:RavenMap_RefreshAll()
		end)
		holder.reveal = addCheck('revealUnexplored', T('Reveal unexplored', 'Раскрыть скрытые области'), 'RIGHT', 'RIGHT', -160)

		holder:HookScript('OnShow', function(self)
			local c = conf()
			self.reveal:SetChecked(not not c.revealUnexplored)
			self.flights:SetChecked(c.showFlights ~= false)
			self.ships:SetChecked(c.showShips ~= false)
			self.dungeons:SetChecked(c.showDungeons ~= false)
			self.raids:SetChecked(c.showRaids ~= false)
			self.worldBosses:SetChecked(c.showWorldBosses ~= false)
			if self.hideIcons then self.hideIcons:SetChecked(not c.hideAllIcons) end
		end)
	end

	-- сразу под пергаментом, в чёрной полосе рамки (не на бумаге)
	local sc = map.ScrollContainer or map
	holder:SetParent(map.BorderFrame or map)
	holder:ClearAllPoints()
	holder:SetPoint('TOPLEFT', sc, 'BOTTOMLEFT', 8, -2)
	holder:SetPoint('TOPRIGHT', sc, 'BOTTOMRIGHT', -8, -2)
	holder:SetFrameLevel(((map.BorderFrame and map.BorderFrame:GetFrameLevel()) or 0) + 50)
	holder:Show()

	-- Кнопка квестовых иконок в стиле Zoom Out
	local qbtn = map.ElvRavenMapQuests
	if not qbtn then
		qbtn = CreateFrame('Button', nil, map, 'UIPanelButtonTemplate')
		qbtn:SetSize(110, 20)
		-- На месте прежней Hide Questie (справа сверху, слева от крестика).
		local close = _G.WorldMapFrameCloseButton
		if close then
			qbtn:SetPoint('RIGHT', close, 'LEFT', -4, 0)
		else
			qbtn:SetPoint('TOPRIGHT', map, 'TOPRIGHT', -40, -8)
		end
		qbtn:SetFrameStrata(map:GetFrameStrata() or 'FULLSCREEN')
		qbtn:SetFrameLevel(((map.BorderFrame and map.BorderFrame:GetFrameLevel()) or 0) + 60)
		qbtn:SetText(T('Hide quests', 'Скрыть квесты'))
		local Skins = E:GetModule('Skins', true)
		if Skins and Skins.HandleButton then pcall(Skins.HandleButton, Skins, qbtn) end
		qbtn:SetScript('OnClick', function() M:RavenMap_ToggleQuestIcons() end)
		qbtn:SetScript('OnEnter', function(self)
			GameTooltip:SetOwner(self, 'ANCHOR_TOP')
			GameTooltip:AddLine(T('Show/hide Questie quest icons on the map', 'Показать/скрыть квестовые иконки Questie на карте'))
			GameTooltip:Show()
		end)
		qbtn:SetScript('OnLeave', function() GameTooltip:Hide() end)
		map.ElvRavenMapQuests = qbtn

		-- Прячем некрасивую штатную Hide Questie: её роль играет наша кнопка.
		local function hideQuestieToggle()
			local qt = _G.Questie_Toggle
			if qt then qt:Hide() end
		end
		hideQuestieToggle()
		if map.HookScript then map:HookScript('OnShow', hideQuestieToggle) end
	end


end

-- ---------------------------------------------------------------------------
-- Zone info plaque (LevelRange-style): continent hover → right side
-- ---------------------------------------------------------------------------
local zonePlaque
local zonePlaqueLastKey
local ZONE_LINE_H = 14

local function ensureZonePlaque()
	if zonePlaque then return zonePlaque end
	local map = _G.WorldMapFrame
	if not map then return end
	local f = CreateFrame('Frame', 'ElvUI_RavenZonePlaque', map)
	f:SetSize(220, 80)
	f:SetFrameStrata(map:GetFrameStrata() or 'FULLSCREEN')
	f:SetFrameLevel((map:GetFrameLevel() or 0) + 130)
	if f.SetTemplate then
		f:SetTemplate('Transparent')
	else
		f:SetBackdrop({
			bgFile = 'Interface\\Buttons\\WHITE8X8',
			edgeFile = 'Interface\\Buttons\\WHITE8X8',
			edgeSize = 1,
			insets = { left = 1, right = 1, top = 1, bottom = 1 },
		})
		f:SetBackdropColor(0.06, 0.06, 0.06, 0.85)
		f:SetBackdropBorderColor(0.7, 0.7, 0.7, 1)
	end
	f.lines = {}
	local function line(i, font)
		local fs = f:CreateFontString(nil, 'OVERLAY', font or 'GameFontNormal')
		fs:SetJustifyH('LEFT')
		fs:SetPoint('TOPLEFT', 10, -8 - (i - 1) * ZONE_LINE_H)
		fs:SetPoint('TOPRIGHT', -10, -8 - (i - 1) * ZONE_LINE_H)
		f.lines[i] = fs
		return fs
	end
	for i = 1, 16 do
		line(i, i == 1 and 'GameFontHighlight' or 'GameFontNormalSmall')
	end
	f:Hide()
	zonePlaque = f
	return f
end

local function setPlaqueLine(i, text, r, g, b)
	local fs = zonePlaque and zonePlaque.lines[i]
	if not fs then return end
	if text then
		fs:SetText(text)
		fs:SetTextColor(r or 1, g or 1, b or 1)
		fs:Show()
	else
		fs:SetText('')
		fs:Hide()
	end
end

local function diplomacyLabel(side)
	local fac = UnitFactionGroup and UnitFactionGroup('player')
	if side == 'Contested' then
		return T('Contested', 'Спорная'), 0.8, 0.6, 0.4
	end
	if fac and side == fac then
		return T('Friendly', 'Дружелюбная'), 0.2, 0.9, 0.2
	end
	return T('Hostile', 'Враждебная'), 0.9, 0.2, 0.2
end

function M:RavenMap_HideZonePlaque()
	if zonePlaque then zonePlaque:Hide() end
	zonePlaqueLastKey = nil
end

function M:RavenMap_UpdateZonePlaque()
	local c = conf()
	if not (c and c.showZoneInfo ~= false) then
		M:RavenMap_HideZonePlaque()
		return
	end
	local map = _G.WorldMapFrame
	if not (map and map:IsShown()) or overlayMode then
		M:RavenMap_HideZonePlaque()
		return
	end
	local mapID = map.GetMapID and map:GetMapID()
	if not isContinentMap(mapID) then
		M:RavenMap_HideZonePlaque()
		return
	end
	local sc = map.ScrollContainer
	if not (sc and sc.IsMouseOver and sc:IsMouseOver() and sc.GetNormalizedCursorPosition) then
		M:RavenMap_HideZonePlaque()
		return
	end
	local x, y = sc:GetNormalizedCursorPosition()
	if not (x and y and x >= 0 and x <= 1 and y >= 0 and y <= 1) then
		M:RavenMap_HideZonePlaque()
		return
	end
	if not (C_Map and C_Map.GetMapInfoAtPosition) then
		M:RavenMap_HideZonePlaque()
		return
	end
	local info = C_Map.GetMapInfoAtPosition(mapID, x, y)
	if not info then
		M:RavenMap_HideZonePlaque()
		return
	end
	local zid, zmin, zmax, side, zname = E:RavenMap_LookupZone(info.mapID, info.name)
	if not (zid and zmin and zmax) then
		M:RavenMap_HideZonePlaque()
		return
	end
	local key = tostring(zid)
	if key == zonePlaqueLastKey and zonePlaque and zonePlaque:IsShown() then
		return
	end
	zonePlaqueLastKey = key

	local f = ensureZonePlaque()
	if not f then return end
	local n = 0
	n = n + 1
	setPlaqueLine(n, zname or info.name, 1, 1, 1)
	n = n + 1
	setPlaqueLine(n, format(T('Levels %d - %d', 'Уровни %d - %d'), zmin, zmax), 0.8, 0.6, 0)
	local dlab, dr, dg, dbc = diplomacyLabel(side)
	n = n + 1
	setPlaqueLine(n, dlab, dr, dg, dbc)

	local zdb = _G.ElvRavenMapZoneInfo
	local inst = zdb and zdb.instByID[zid]
	if inst and #inst > 0 then
		n = n + 1
		setPlaqueLine(n, ' ', 1, 1, 1)
		n = n + 1
		setPlaqueLine(n, T('Instances:', 'Подземелья:'), 0.8, 0.6, 0)
		for _, row in ipairs(inst) do
			n = n + 1
			setPlaqueLine(n, format('%s %s', row[1], row[2]), 1, 1, 1)
		end
	end
	local raids = zdb and zdb.raidByID[zid]
	if raids and #raids > 0 then
		n = n + 1
		setPlaqueLine(n, ' ', 1, 1, 1)
		n = n + 1
		setPlaqueLine(n, T('Raids:', 'Рейды:'), 0.8, 0.6, 0)
		for _, row in ipairs(raids) do
			n = n + 1
			setPlaqueLine(n, format('%s %s', row[1], row[2]), 1, 1, 1)
		end
	end
	for i = n + 1, #f.lines do
		setPlaqueLine(i, nil)
	end

	local height = 16 + n * ZONE_LINE_H
	f:SetHeight(height)
	f:ClearAllPoints()
	local host = sc or map
	f:SetPoint('BOTTOMRIGHT', host, 'BOTTOMRIGHT', -8, 8)
	f:SetParent(map)
	f:SetFrameStrata(map:GetFrameStrata() or 'FULLSCREEN')
	f:SetFrameLevel((map:GetFrameLevel() or 0) + 130)
	f:Show()
end

-- Название открытой карты (та, что смотрим) — над пергаментом по центру.
-- Не вешать на BorderFrame: клип детей + смещение вниз прячет текст.
function M:RavenMap_EnsureTitle()
	local map = _G.WorldMapFrame
	if not map then return end
	local holder = map.ElvRavenMapTitleHolder
	if not holder then
		holder = CreateFrame('Frame', 'ElvUI_RavenMapTitleHolder', map)
		holder:SetSize(420, 24)
		local title = holder:CreateFontString(nil, 'OVERLAY', 'GameFontNormalLarge')
		title:SetAllPoints()
		title:SetTextColor(1, 0.82, 0)
		title:SetJustifyH('CENTER')
		title:SetJustifyV('MIDDLE')
		title:SetWordWrap(false)
		holder.title = title
		map.ElvRavenMapTitleHolder = holder
		map.ElvRavenMapTitle = title
	end
	holder:SetFrameStrata(map:GetFrameStrata() or 'FULLSCREEN')
	holder:SetFrameLevel((map:GetFrameLevel() or 0) + 120)
	holder:ClearAllPoints()
	local sc = map.ScrollContainer
	if sc then
		holder:SetPoint('BOTTOM', sc, 'TOP', 0, 8)
	else
		holder:SetPoint('TOP', map, 'TOP', 0, -36)
	end
	holder:Show()
	M:RavenMap_UpdateTitle()
end

function M:RavenMap_UpdateTitle()
	local map = _G.WorldMapFrame
	local title = map and map.ElvRavenMapTitle
	if not title then return end
	local name
	local id = map.GetMapID and map:GetMapID()
	if id and C_Map and C_Map.GetMapInfo then
		local info = C_Map.GetMapInfo(id)
		name = info and info.name
	end
	if (not name or name == '') and _G.WorldMapZoneDropDown then
		local btn = _G.WorldMapZoneDropDown.Text or _G.WorldMapZoneDropDownText
		if btn and btn.GetText then name = btn:GetText() end
	end
	title:SetText(name or '')
end

function M:RavenMap_RefreshAll()
	M:RavenMap_EnsureControls()
	M:RavenMap_EnsureTitle()
	M:RavenMap_RefreshReveal()
	M:RavenMap_RefreshFlightPins()
	M:RavenMap_RefreshTransportPins()
	M:RavenMap_RefreshInstancePins()
	if conf().hideAllIcons then M:RavenMap_SetIconsHidden(true) end
	M:RavenMap_ApplyQuestIcons()
	M:RavenMap_UpdateQuestButton()
end

function M:RavenMap_SetIconsHidden(hide)
	conf().hideAllIcons = hide and true or false

	if hide then
		for _, pin in ipairs(flightPins) do pin:Hide() end
		for _, pin in ipairs(transportPins) do pin:Hide() end
		for _, pin in ipairs(instancePins) do pin:Hide() end
	else
		M:RavenMap_RefreshAll()
	end
	M:RavenMap_ApplyQuestIcons()
	M:RavenMap_UpdateQuestButton()
	local map = _G.WorldMapFrame
	local cb = map and map.ElvRavenMapChecks and map.ElvRavenMapChecks.hideIcons
	if cb then cb:SetChecked(not hide) end
end

function M:RavenMap_ApplyIconVisibility()
	M:RavenMap_SetIconsHidden(not conf().hideAllIcons)
end

function M:RavenMap_ApplyQuestIcons()
	local qq = _G.QuestieQuest
	if not (qq and qq.ToggleNotes) and _G.QuestieLoader and _G.QuestieLoader.ImportModule then
		local ok, mod = pcall(_G.QuestieLoader.ImportModule, _G.QuestieLoader, 'QuestieQuest')
		if ok then qq = mod end
	end
	if not (qq and qq.ToggleNotes) then return end
	local show = not (questIconsHidden or conf().hideAllIcons)

	-- Questie решает, что скрывать, по Questie.db.char.enabled.
	local Q = _G.Questie
	if Q and Q.db and Q.db.char then Q.db.char.enabled = show end
	pcall(qq.ToggleNotes, qq, show)

	-- Добиваем оставшиеся видимые иконки (FakeHide не всех гасит).
	if not show then
		for i = 1, 6000 do
			local f = _G['QuestieFrame' .. i]
			if f and f:IsShown() then
				if f.FakeHide then pcall(f.FakeHide, f) else f:Hide() end
			end
		end
	else
		-- ToggleNotes(true) вернёт свои; чужие карты Questie сам отфильтрует.
	end
end

function M:RavenMap_UpdateQuestButton()
	local map = _G.WorldMapFrame
	local btn = map and map.ElvRavenMapQuests
	if not btn then return end
	btn:SetText((questIconsHidden or conf().hideAllIcons) and T('Show quests', 'Показать квесты') or T('Hide quests', 'Скрыть квесты'))
end

function M:RavenMap_ToggleQuestIcons()
	questIconsHidden = not questIconsHidden
	M:RavenMap_ApplyQuestIcons()
	M:RavenMap_UpdateQuestButton()
end

-- Questie/HBD на Raven оставляет видимыми пины чужих UiMapID (напр. Northwind 5686
-- и Elwynn на карте Stormwind 1453) → визуальное задвоение квестов.
-- На континенте/мире гасить нельзя: у всех зоновых пинов UiMapID ≠ cur, иначе карта пустая.
local function mapIsUnder(childID, ancestorID)
	if not (childID and ancestorID) then return false end
	if childID == ancestorID then return true end
	local id = childID
	for _ = 1, 10 do
		local info = C_Map.GetMapInfo(id)
		if not (info and info.parentMapID and info.parentMapID ~= 0) then return false end
		if info.parentMapID == ancestorID then return true end
		id = info.parentMapID
	end
	return false
end

-- Цвет иконки зависит от квеста: иконки одного квеста одного цвета,
-- разные квесты получают разные цвета из палитры.
local QUEST_PALETTE = {
	{ 1.00, 0.35, 0.35 }, -- red
	{ 0.40, 1.00, 0.40 }, -- green
	{ 0.45, 0.65, 1.00 }, -- blue
	{ 1.00, 0.90, 0.35 }, -- yellow
	{ 0.45, 1.00, 1.00 }, -- cyan
	{ 1.00, 0.50, 1.00 }, -- magenta
	{ 1.00, 0.60, 0.30 }, -- orange
	{ 0.75, 0.85, 1.00 }, -- pale blue
}
local questColorIndex = {}
local questColorCount = 0

local function colorForQuest(questID)
	local idx = questColorIndex[questID]
	if not idx then
		questColorCount = questColorCount + 1
		idx = ((questColorCount - 1) % #QUEST_PALETTE) + 1
		questColorIndex[questID] = idx
	end
	return QUEST_PALETTE[idx]
end

local hoverQuestID
local function setGlow(f, on)
	if f.glowTexture then f.glowTexture:SetAlpha(on and 1 or 0) end
end

local function bindGlow(f)
	if f._ravenGlowHooked then return end
	f._ravenGlowHooked = true
	f:HookScript('OnEnter', function(self)
		local qid = self.data and (self.data.Id or (self.data.QuestData and self.data.QuestData.Id))
		hoverQuestID = qid
		for j = 1, 6000 do
			local g = _G['QuestieFrame' .. j]
			if g and g.data then
				local gid = g.data.Id or (g.data.QuestData and g.data.QuestData.Id)
				if gid == qid then setGlow(g, true) end
			end
		end
	end)
	f:HookScript('OnLeave', function()
		hoverQuestID = nil
		for j = 1, 6000 do
			local g = _G['QuestieFrame' .. j]
			if g then setGlow(g, false) end
		end
	end)
end

function M:RavenMap_ApplyIconTint()
	for i = 1, 6000 do
		local f = _G['QuestieFrame' .. i]
		if f and f.texture and f.data then
			local qid = f.data.Id or (f.data.QuestData and f.data.QuestData.Id)
			local qtype = f.data.Type
			if qid and qtype ~= 'available' and qtype ~= 'complete' then
				local c = colorForQuest(qid)
				f.texture:SetVertexColor(c[1], c[2], c[3])
			else
				f.texture:SetVertexColor(1, 1, 1)
			end
			-- фон-подсветка только у наведённого квеста
			setGlow(f, qid ~= nil and qid == hoverQuestID)
			bindGlow(f)
		end
	end
end

function M:RavenMap_HideForeignQuestiePins()
	if conf().hideAllIcons or questIconsHidden then
		for i = 1, 6000 do
			local f = _G['QuestieFrame' .. i]
			if f and f:IsShown() then
				if f.FakeHide then pcall(f.FakeHide, f) else f:Hide() end
			end
		end
		return
	end
	local map = _G.WorldMapFrame
	if not (map and map.GetMapID) then return end
	local cur = map:GetMapID()
	if not cur then return end
	-- Континент / мир: Questie кладёт зоновые пины с их UiMapID — оставляем.
	if isContinentMap(cur) then return end
	local curInfo = C_Map.GetMapInfo(cur)
	if curInfo and curInfo.mapType and curInfo.mapType < MAP_ZONE then return end

	local function underWorldMap(frame)
		local p = frame.GetParent and frame:GetParent()
		for _ = 1, 10 do
			if not p then return false end
			if p == map then return true end
			p = p.GetParent and p:GetParent()
		end
		return false
	end

	for i = 1, 6000 do
		local f = _G['QuestieFrame' .. i]
		if f and f.IsShown and f:IsShown() and f.UiMapID and not mapIsUnder(f.UiMapID, cur) then
			if underWorldMap(f) then
				f:Hide()
			end
		end
	end
end

local questieCullTicker

function M:RavenMap_ScheduleQuestiePinCull()
	M:RavenMap_HideForeignQuestiePins()
	if _G.C_Timer and _G.C_Timer.After then
		_G.C_Timer.After(0.05, function() M:RavenMap_HideForeignQuestiePins() end)
		_G.C_Timer.After(0.3, function() M:RavenMap_HideForeignQuestiePins() end)
		_G.C_Timer.After(1.0, function() M:RavenMap_HideForeignQuestiePins() end)
	end
	-- Questie/HBD периодически снова Show чужие пины — держим тикер, пока карта открыта.
	if questieCullTicker then return end
	if _G.C_Timer and _G.C_Timer.NewTicker then
		questieCullTicker = _G.C_Timer.NewTicker(0.25, function()
			local map = _G.WorldMapFrame
			if not (map and map.IsShown and map:IsShown()) then
				questieCullTicker:Cancel()
				questieCullTicker = nil
				return
			end
			M:RavenMap_HideForeignQuestiePins()
			M:RavenMap_ApplyIconTint()
		end)
	end
end

local function stillOnOpenedInstance(cur)
	if not cur then return false end
	local uiMaps = instanceUiMaps()
	if not uiMaps then return false end
	for _, id in pairs(uiMaps) do
		if id == cur then return true end
	end
	return false
end

function M:RavenMap_OnMapChanged()
	-- Drop Back only when user left both the instance and its entrance zone.
	-- Never clear while SetMapID from Open/Close is in flight (GetMapID can lag).
	if instanceReturnMap and not suppressInstanceReturnClear then
		local map = _G.WorldMapFrame
		local cur = map and map.GetMapID and map:GetMapID()
		local ret = tonumber(M._ravenInstanceReturn or instanceReturnMap)
		-- Parent-nav landed on Azeroth (947) / continent instead of zone — bounce to entrance.
		if ret and cur and cur ~= ret and not stillOnOpenedInstance(cur) then
			local info = C_Map.GetMapInfo(cur)
			local bounced = (cur == 947) or (info and info.mapType and info.mapType <= 2)
			if bounced then
				logInstanceNav(format('OnMapChanged bounce %s → zone %s', tostring(cur), tostring(ret)))
				suppressInstanceReturnClear = true
				map:SetMapID(ret)
				suppressInstanceReturnClear = false
				instanceReturnMap = nil
				M._ravenInstanceReturn = nil
				local btn = map.ElvRavenInstanceBack
				if btn then btn.returnMap = nil; btn:Hide() end
				M:RavenMap_UpdateTitle()
				M:RavenMap_RefreshAll()
				M:RavenMap_ScheduleQuestiePinCull()
				return
			end
		end
		if cur == instanceReturnMap then
			-- Arrived at entrance zone — Back done.
			instanceReturnMap = nil
			M._ravenInstanceReturn = nil
			local btn = map and map.ElvRavenInstanceBack
			if btn then btn.returnMap = nil end
		elseif not stillOnOpenedInstance(cur) then
			instanceReturnMap = nil
			M._ravenInstanceReturn = nil
			local btn = map and map.ElvRavenInstanceBack
			if btn then btn.returnMap = nil end
		end
	end
	M:RavenMap_UpdateTitle()
	M:RavenMap_RefreshAll()
	M:RavenMap_ScheduleQuestiePinCull()
end

function M:RavenMap_Initialize()
	G.general.ravenWorldMap = G.general.ravenWorldMap or {
		revealUnexplored = false,
		showFlights = true,
		showShips = true,
		showCanoe = false,
		showDungeons = true,
		showRaids = true,
		showWorldBosses = true,
		showZoneInfo = true,
		hideAllIcons = false,
	}
	local c = E.global.general.ravenWorldMap
	if c.revealUnexplored == nil then c.revealUnexplored = false end
	if c.showFlights == nil then c.showFlights = true end
	if c.showShips == nil then c.showShips = true end
	if c.showDungeons == nil then c.showDungeons = true end
	if c.showRaids == nil then c.showRaids = true end
	if c.showWorldBosses == nil then c.showWorldBosses = true end
	if c.showZoneInfo == nil then c.showZoneInfo = true end
	if c.hideAllIcons == nil then c.hideAllIcons = false end
	db = c

	M:RavenMap_EnsureControls()
	M:RavenMap_EnsureTitle()

	-- Blizzard FlightPoint provider only shows own faction; hide its pins whenever it refreshes
	if FlightPointPinMixin and FlightPointPinMixin.OnAcquired then
		hooksecurefunc(FlightPointPinMixin, 'OnAcquired', function(self)
			if conf().showFlights ~= false then
				self:Hide()
			end
		end)
	end

	-- leftover Atlas preview from older builds
	local oldPrev = _G.ElvUI_RavenTransportPreview
	if oldPrev then oldPrev:Hide(); oldPrev:SetParent(nil) end

	local map = _G.WorldMapFrame
	if map then
		-- One extra zoom-in step past Blizzard max (~+35%). Same layerIndex as last stock level.
		local EXTRA_ZOOM_MULT = 1.35
		local function extendMaxZoom(sc)
			if not (sc and type(sc.zoomLevels) == 'table' and #sc.zoomLevels > 0) then return end
			local last = sc.zoomLevels[#sc.zoomLevels]
			if not (last and last.scale) or last.elvRavenExtra then return end
			sc.zoomLevels[#sc.zoomLevels + 1] = {
				scale = last.scale * EXTRA_ZOOM_MULT,
				layerIndex = last.layerIndex or 1,
				elvRavenExtra = true,
			}
		end

		-- Mouse-wheel zoom: force FULL mode (1=SMOOTH, 2=FULL, 3=NONE). Invalid modes mute the wheel.
		local function ensureWheelZoom()
			local sc = map.ScrollContainer
			if not sc then return end
			sc:EnableMouseWheel(true)
			local full = _G.MAP_CANVAS_MOUSE_WHEEL_ZOOM_BEHAVIOR_FULL or 2
			if sc.SetMouseWheelZoomMode then
				sc:SetMouseWheelZoomMode(full)
			else
				sc.mouseWheelZoomMode = full
			end
			if sc.CreateZoomLevels and not sc.ElvRavenCreateZoomHook then
				sc.ElvRavenCreateZoomHook = true
				hooksecurefunc(sc, 'CreateZoomLevels', function(self)
					extendMaxZoom(self)
				end)
			end
			extendMaxZoom(sc)
			if not sc.ElvRavenWheelZoom then
				sc.ElvRavenWheelZoom = true
				-- Zoom exactly under cursor; never below default (min) scale.
				sc:SetScript('OnMouseWheel', function(self, delta)
					local fullMode = _G.MAP_CANVAS_MOUSE_WHEEL_ZOOM_BEHAVIOR_FULL or 2
					if self.SetMouseWheelZoomMode then
						self:SetMouseWheelZoomMode(fullMode)
					else
						self.mouseWheelZoomMode = fullMode
					end
					extendMaxZoom(self)
					if not self.InstantPanAndZoom or not self.GetCurrentZoomRange then return end
					local nx, ny = 0.5, 0.5
					if self.GetNormalizedCursorPosition then
						local x, y = self:GetNormalizedCursorPosition()
						if x and y then nx, ny = x, y end
					end
					local nextOut, nextIn = self:GetCurrentZoomRange()
					local cur = self:GetCanvasScale() or 1
					if delta > 0 then
						if nextIn and nextIn > cur + 0.001 then
							self:InstantPanAndZoom(nextIn, nx, ny)
						end
					else
						if nextOut and nextOut < cur - 0.001 then
							self:InstantPanAndZoom(nextOut, nx, ny)
						end
					end
				end)
			end
		end

		local function resetMapZoom()
			local sc = map.ScrollContainer
			if sc and sc.ResetZoom then
				pcall(sc.ResetZoom, sc)
			end
		end

		ensureWheelZoom()

		-- M closed world map while flight/ships overlay was up → next open = player zone, not overlay.
		local reopenPlayerZone = false
		map:HookScript('OnHide', function()
			if overlayMode then
				reopenPlayerZone = true
				M:RavenMap_CloseOverlay()
			end
			-- Closing while on dungeon/raid interior leaves mapID stuck there → next M
			-- opens with 0 flight/dungeon outdoor pins. Snap back to entrance / player zone.
			local cur = map.GetMapID and map:GetMapID()
			local ret = tonumber(M._ravenInstanceReturn or instanceReturnMap)
			if instanceReturnMap then
				instanceReturnMap = nil
				M._ravenInstanceReturn = nil
				M:RavenMap_UpdateInstanceBack()
			end
			if cur and stillOnOpenedInstance(cur) then
				local dest = ret
				if not (dest and C_Map.GetMapInfo(dest)) then
					dest = C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit('player')
				end
				if dest and C_Map.GetMapInfo(dest) and map.SetMapID then
					suppressInstanceReturnClear = true
					map:SetMapID(dest)
					suppressInstanceReturnClear = false
				end
			end
			M:RavenMap_HideZonePlaque()
			-- Next open starts zoomed out.
			resetMapZoom()
		end)
		map:HookScript('OnShow', function()
			if reopenPlayerZone then
				reopenPlayerZone = false
				M:RavenMap_CloseOverlay()
				local id = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit('player')
				if id and map.SetMapID then
					map:SetMapID(id)
				elseif _G.SetMapToCurrentZone then
					_G.SetMapToCurrentZone()
				end
			end
			-- Rigid center: UIPanel + other frames must not shove the smaller map.
			if E and E.UIParent then
				map:ClearAllPoints()
				map:SetPoint('CENTER', E.UIParent, 'CENTER', 0, 0)
			end
			ensureWheelZoom()
			resetMapZoom()
			M:RavenMap_EnsureControls()
			M:RavenMap_EnsureTitle()
			M:RavenMap_RefreshAll()
			M:RavenMap_ScheduleQuestiePinCull()
		end)
		if not map.ElvRavenZonePlaqueHook then
			map.ElvRavenZonePlaqueHook = true
			local elapsed = 0
			map:HookScript('OnUpdate', function(_, dt)
				elapsed = elapsed + (dt or 0)
				if elapsed < 0.08 then return end
				elapsed = 0
				M:RavenMap_UpdateZonePlaque()
			end)
		end
		if type(map.OnMapChanged) == 'function' and not map.ElvRavenMapChangedHook then
			map.ElvRavenMapChangedHook = true
			hooksecurefunc(map, 'OnMapChanged', function()
				if overlayMode then
					M:RavenMap_CloseOverlay()
				end
				M:RavenMap_HideZonePlaque()
				M:RavenMap_OnMapChanged()
			end)
		end
		-- Instance maps parent = Azeroth 947. Zoom-out / RMB / NavBar "up" call
		-- NavigateToParentMap → global world. Redirect to entrance zone instead.
		if type(map.NavigateToParentMap) == 'function' and not map.ElvRavenNavParentHook then
			map.ElvRavenNavParentHook = true
			local origNav = map.NavigateToParentMap
			map.NavigateToParentMap = function(self, ...)
				local ret = M._ravenInstanceReturn or instanceReturnMap
				ret = tonumber(ret)
				if ret and C_Map and C_Map.GetMapInfo(ret) then
					logInstanceNav(format('NavigateToParent → zone %s (skip Azeroth)', tostring(ret)))
					M:RavenMap_CloseInstanceView()
					return
				end
				return origNav(self, ...)
			end
		end
		-- re-anchor pins when canvas size changes (zoom)
		local sc = map.ScrollContainer
		if sc and not sc.ElvRavenPinHook then
			sc.ElvRavenPinHook = true
			sc:HookScript('OnSizeChanged', function()
				if overlayMode then return end
				M:RavenMap_RefreshFlightPins()
				M:RavenMap_RefreshTransportPins()
				M:RavenMap_RefreshInstancePins()
			end)
		end
	end
end

hooksecurefunc(M, 'Initialize', function()
	if not E.private.general.worldMap then return end
	M:RavenMap_Initialize()
end)



















