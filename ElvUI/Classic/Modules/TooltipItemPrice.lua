-- TooltipItemPrice :: цена продажи предмета в тултипе (ElvUI)
--
-- В 1.14 у ElvUI нет строки со стоимостью продажи вендору. Добавляем её сами:
-- 11-е поле GetItemInfo — sellPrice в меди. Работает и в основном тултипе, и в
-- ItemRef (ссылки в чате), и в сравнительных тултипах.

local E = unpack(ElvUI)
if type(E) ~= 'table' then return end

local GetItemInfo = GetItemInfo
local floor = floor
local unpack = unpack

local MODULE_NAME = 'TooltipItemPrice'

local GOLD_ICON = '|TInterface\\MoneyFrame\\UI-GoldIcon:14:14:0:0|t'
local SILVER_ICON = '|TInterface\\MoneyFrame\\UI-SilverIcon:14:14:0:0|t'
local COPPER_ICON = '|TInterface\\MoneyFrame\\UI-CopperIcon:14:14:0:0|t'

-- Стандартный вид: 50[золото] 82[серебро] 66[медь], нулевые старшие единицы опускаем.
local function MoneyText(copper)
	local gold = floor(copper / 10000)
	local silver = floor((copper % 10000) / 100)
	local copperLeft = copper % 100
	local parts = {}
	if gold > 0 then
		parts[#parts + 1] = gold .. GOLD_ICON
		parts[#parts + 1] = silver .. SILVER_ICON
	elseif silver > 0 then
		parts[#parts + 1] = silver .. SILVER_ICON
	end
	parts[#parts + 1] = copperLeft .. COPPER_ICON
	return table.concat(parts, ' ')
end

local function AddPrice(tt)
	if E.db and E.db.tooltip and E.db.tooltip.itemPrice == false then return end
	if not tt or (tt.IsForbidden and tt:IsForbidden()) then return end
	-- Один и тот же тултип может пройти через несколько хуков (модуль, плагин,
	-- повторная загрузка) — строку добавляем ровно один раз на показ.
	if tt.ravenPriceShown then return end
	if not tt.GetItem and not (_G.TooltipUtil and TooltipUtil.GetDisplayedItem) then return end

	local name, link
	if _G.TooltipUtil and TooltipUtil.GetDisplayedItem then
		name, link = TooltipUtil.GetDisplayedItem(tt)
	end
	if not link and tt.GetItem then
		name, link = tt:GetItem()
	end
	if not link then return end

	local sellPrice = select(11, GetItemInfo(link))
	if type(sellPrice) ~= 'number' or sellPrice <= 0 then return end

	tt.ravenPriceShown = true
	tt:AddDoubleLine('Продажа:', MoneyText(sellPrice), 1, 1, 1, 1, 0.82, 0)
	if tt.Show then tt:Show() end
end

local function Register(tt)
	if not tt or tt.__ravenPriceHooked then return end
	tt.__ravenPriceHooked = true
	tt:HookScript('OnTooltipSetItem', AddPrice)
	tt:HookScript('OnTooltipCleared', function(t) t.ravenPriceShown = nil end)
end

local function RegisterAll()
	Register(_G.GameTooltip)
	Register(_G.ItemRefTooltip)
	Register(_G.ShoppingTooltip1)
	Register(_G.ShoppingTooltip2)
end

-- Хук ставим на PLAYER_LOGIN, а не при загрузке файла: ElvUI вешает свои хуки
-- в инициализации модуля Tooltip и должен оказаться раньше нас, иначе строка
-- «Продажа» встаёт между ID и Bags. С нашим хуком последним она идёт после ID.
local watcher = CreateFrame('Frame')
watcher:RegisterEvent('PLAYER_LOGIN')
watcher:RegisterEvent('PLAYER_ENTERING_WORLD')
watcher:SetScript('OnEvent', function()
	RegisterAll()
end)

-- Если файл догрузился уже в мире (LOD) — ставим сразу.
if _G.IsLoggedIn and IsLoggedIn() then RegisterAll() end








