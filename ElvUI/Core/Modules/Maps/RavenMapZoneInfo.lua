-- Zone level / instances / raids for continent map hover (LevelRange-Turtle + Raven ids).
-- Keys: uiMapID. Fallback by English zone name for locale edge cases.
local E = unpack(ElvUI)

local SIDE_A, SIDE_H, SIDE_C = 'Alliance', 'Horde', 'Contested'

-- { min, max, side }
local BY_ID = {
	-- Eastern Kingdoms
	[1429] = { 1, 10, SIDE_A },   -- Elwynn
	[1426] = { 1, 10, SIDE_A },   -- Dun Morogh
	[1420] = { 1, 10, SIDE_H },   -- Tirisfal
	[1432] = { 10, 20, SIDE_A },  -- Loch Modan
	[1421] = { 10, 20, SIDE_H },  -- Silverpine
	[1436] = { 10, 20, SIDE_A },  -- Westfall
	[1433] = { 15, 25, SIDE_C },  -- Redridge
	[1431] = { 18, 30, SIDE_C },  -- Duskwood
	[1424] = { 20, 30, SIDE_C },  -- Hillsbrad
	[1437] = { 20, 30, SIDE_C },  -- Wetlands
	[1416] = { 30, 40, SIDE_C },  -- Alterac
	[1417] = { 30, 40, SIDE_C },  -- Arathi
	[1434] = { 30, 45, SIDE_C },  -- STV
	[1418] = { 35, 45, SIDE_C },  -- Badlands
	[1435] = { 35, 45, SIDE_C },  -- Swamp of Sorrows
	[1425] = { 40, 50, SIDE_C },  -- Hinterlands
	[1427] = { 43, 50, SIDE_C },  -- Searing Gorge
	[1419] = { 45, 55, SIDE_C },  -- Blasted Lands
	[1428] = { 50, 58, SIDE_C },  -- Burning Steppes
	[1422] = { 51, 58, SIDE_C },  -- WPL
	[1423] = { 53, 60, SIDE_C },  -- EPL
	[1430] = { 55, 60, SIDE_C },  -- Deadwind Pass
	-- Kalimdor
	[1411] = { 1, 10, SIDE_H },   -- Durotar
	[1412] = { 1, 10, SIDE_H },   -- Mulgore
	[1438] = { 1, 10, SIDE_A },   -- Teldrassil
	[1439] = { 10, 20, SIDE_A },  -- Darkshore
	[1413] = { 10, 25, SIDE_H },  -- Barrens
	[1442] = { 15, 27, SIDE_C },  -- Stonetalon
	[1440] = { 18, 30, SIDE_C },  -- Ashenvale
	[1441] = { 25, 35, SIDE_C },  -- Thousand Needles
	[1443] = { 30, 40, SIDE_C },  -- Desolace
	[1445] = { 35, 45, SIDE_C },  -- Dustwallow
	[1444] = { 40, 50, SIDE_C },  -- Feralas
	[1446] = { 40, 50, SIDE_C },  -- Tanaris
	[1447] = { 45, 55, SIDE_C },  -- Azshara
	[1448] = { 48, 55, SIDE_C },  -- Felwood
	[1449] = { 48, 55, SIDE_C },  -- Un'Goro
	[1451] = { 55, 60, SIDE_C },  -- Silithus
	[1452] = { 55, 60, SIDE_C },  -- Winterspring
	[1450] = { 1, 60, SIDE_C },   -- Moonglade
	-- Capitals → parent zone ranges
	[1453] = { 1, 10, SIDE_A },   -- Stormwind → Elwynn
	[1455] = { 1, 10, SIDE_A },   -- Ironforge
	[1457] = { 1, 10, SIDE_A },   -- Darnassus
	[1454] = { 1, 10, SIDE_H },   -- Orgrimmar
	[1456] = { 1, 10, SIDE_H },   -- Thunder Bluff
	[1458] = { 1, 10, SIDE_H },   -- Undercity
	-- Raven / Turtle
	[5513] = { 1, 10, SIDE_A },   -- Thalassian Highlands
	[5509] = { 1, 10, SIDE_A },   -- Alah'Thalas
	[5512] = { 1, 10, SIDE_H },   -- Blackstone Island
	[5686] = { 28, 34, SIDE_C },  -- Northwind
	[5685] = { 29, 34, SIDE_C },  -- Balor
	[5684] = { 33, 38, SIDE_C },  -- Grim Reaches
	[5510] = { 39, 46, SIDE_C },  -- Gilneas
	[5505] = { 48, 53, SIDE_C },  -- Gillijim
	[5504] = { 48, 53, SIDE_C },  -- Lapidis
	[5507] = { 54, 60, SIDE_C },  -- Tel'Abim
	[5502] = { 55, 60, SIDE_C },  -- Scarlet Enclave
	[5501] = { 58, 60, SIDE_C },  -- Hyjal
}

-- { {name, "(levels)"}, ... }
local INST_BY_ID = {
	[1436] = { { 'Deadmines', '(17-26)' } },
	[1413] = {
		{ 'Wailing Caverns', '(17-24)' },
		{ 'Razorfen Kraul', '(25-30)' },
		{ 'Razorfen Downs', '(33-45)' },
	},
	[1421] = { { 'Shadowfang Keep', '(22-30)' } },
	[1426] = { { 'Gnomeregan', '(29-38)' } },
	[1420] = { { 'The Scarlet Monastery', '(34-45)' } },
	[1418] = { { 'Uldaman', '(35-47)' } },
	[1443] = { { 'Maraudon', '(46-55)' } },
	[1435] = { { 'The Sunken Temple', '(45-55)' } },
	[1427] = {
		{ 'Blackrock Depths', '(52-60)' },
		{ 'Blackrock Spire', '(58-60)' },
	},
	[1423] = { { 'Stratholme', '(58-60)' } },
	[1444] = { { 'Dire Maul', '(55-60)' } },
	[1422] = { { 'Scholomance', '(57-60)' } },
	[1411] = { { 'Ragefire Chasm', '(13-18)' } },
	[1440] = {
		{ 'Blackfathom Deeps', '(24-32)' },
		{ 'The Crescent Grove', '(32-38)' },
	},
	[5510] = { { 'Gilneas City', '(43-49)' } },
	[1428] = {
		{ 'Hateforge Quarry', '(52-60)' },
		{ 'Blackrock Depths', '(52-60)' },
		{ 'Blackrock Spire', '(58-60)' },
	},
	[1430] = { { 'Karazhan Crypt', '(58-60)' } },
	[1429] = {
		{ 'The Stockades', '(24-32)' },
		{ 'Stormwind Vault', '(60+)' },
	},
	[1453] = {
		{ 'The Stockades', '(24-32)' },
		{ 'Stormwind Vault', '(60+)' },
	},
	[1446] = {
		{ "Zul'Farrak", '(44-54)' },
		{ 'Caverns of Time: The Black Morass', '(60+)' },
	},
	[5685] = { { 'Stormwrought Ruins', '(35-41)' } },
	[1437] = { { 'Dragonmaw Retreat', '(27-33)' } },
}

local RAID_BY_ID = {
	[1423] = { { 'Naxxramas', '(60+)' } },
	[1445] = { { "Onyxia's Lair", '(60+)' } },
	[1451] = {
		{ "Ruins of Ahn'Qiraj", '(60+)' },
		{ "Temple of Ahn'Qiraj", '(60+)' },
	},
	[1434] = { { "Zul'Gurub", '(60+)' } },
	[5501] = { { 'Emerald Sanctum', '(60+)' } },
	[1430] = {
		{ 'Lower Karazhan Halls', '(60+)' },
		{ 'Tower of Karazhan', '(60+)' },
	},
}

-- Capitals inherit parent instances where useful
INST_BY_ID[1454] = INST_BY_ID[1411] -- Org → RFC
INST_BY_ID[1455] = INST_BY_ID[1426] -- IF → Gnomeregan
INST_BY_ID[1458] = INST_BY_ID[1420] -- UC → SM

-- English name fallback (trimmed)
local BY_NAME = {}
local function addName(id, en)
	local z = BY_ID[id]
	if z then BY_NAME[en] = { id = id, min = z[1], max = z[2], side = z[3] } end
end
addName(1429, 'Elwynn Forest'); addName(1426, 'Dun Morogh'); addName(1420, 'Tirisfal Glades')
addName(1432, 'Loch Modan'); addName(1421, 'Silverpine Forest'); addName(1436, 'Westfall')
addName(1433, 'Redridge Mountains'); addName(1431, 'Duskwood'); addName(1424, 'Hillsbrad Foothills')
addName(1437, 'Wetlands'); addName(1416, 'Alterac Mountains'); addName(1417, 'Arathi Highlands')
addName(1434, 'Stranglethorn Vale'); addName(1418, 'Badlands'); addName(1435, 'Swamp of Sorrows')
addName(1425, 'The Hinterlands'); addName(1427, 'Searing Gorge'); addName(1419, 'Blasted Lands')
addName(1428, 'Burning Steppes'); addName(1422, 'Western Plaguelands'); addName(1423, 'Eastern Plaguelands')
addName(1430, 'Deadwind Pass'); addName(1411, 'Durotar'); addName(1412, 'Mulgore')
addName(1438, 'Teldrassil'); addName(1439, 'Darkshore'); addName(1413, 'The Barrens')
addName(1442, 'Stonetalon Mountains'); addName(1440, 'Ashenvale'); addName(1441, 'Thousand Needles')
addName(1443, 'Desolace'); addName(1445, 'Dustwallow Marsh'); addName(1444, 'Feralas')
addName(1446, 'Tanaris'); addName(1447, 'Azshara'); addName(1448, 'Felwood')
addName(1449, "Un'Goro Crater"); addName(1451, 'Silithus'); addName(1452, 'Winterspring')
addName(1450, 'Moonglade')
addName(1453, 'Stormwind City'); addName(1455, 'Ironforge'); addName(1457, 'Darnassus')
addName(1454, 'Orgrimmar'); addName(1456, 'Thunder Bluff'); addName(1458, 'Undercity')
addName(5513, 'Thalassian Highlands'); addName(5509, "Alah'Thalas"); addName(5512, 'Blackstone Island')
addName(5686, 'Northwind'); addName(5685, 'Balor'); addName(5684, 'Grim Reaches')
addName(5510, 'Gilneas'); addName(5505, "Gillijim's Isle"); addName(5504, 'Lapidis Isle')
addName(5507, "Tel'Abim"); addName(5502, 'Scarlet Enclave'); addName(5501, 'Hyjal')

local SUBZONE = {
	['Stormwind City'] = 1429,
	['Ironforge'] = 1426,
	['Darnassus'] = 1438,
	['Orgrimmar'] = 1411,
	['Thunder Bluff'] = 1412,
	['Undercity'] = 1420,
	["Alah'Thalas"] = 5513,
}

_G.ElvRavenMapZoneInfo = {
	byID = BY_ID,
	instByID = INST_BY_ID,
	raidByID = RAID_BY_ID,
	byName = BY_NAME,
	subzone = SUBZONE,
}

function E:RavenMap_LookupZone(mapID, name)
	local db = _G.ElvRavenMapZoneInfo
	if not db then return end
	if name then
		name = name:match('^%s*(.-)%s*$') or name
		local sub = db.subzone[name]
		if sub then mapID = sub end
	end
	local z = mapID and db.byID[mapID]
	if z then
		return mapID, z[1], z[2], z[3], (name or (C_Map and C_Map.GetMapInfo(mapID) and C_Map.GetMapInfo(mapID).name))
	end
	if name and db.byName[name] then
		local e = db.byName[name]
		return e.id, e.min, e.max, e.side, name
	end
end
