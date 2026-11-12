-- ElvUI :: compatibility shims for the bag sorter (Raven build)
--
-- ElvUI 13.35's sorting lives in Core/Modules/Bags/Sort.lua and captures four client APIs
-- as locals the moment that file loads:
--
--     local GetItemFamily            = GetItemFamily
--     local GetContainerItemID       = GetContainerItemID or (C_Container and ...)
--     local GetContainerNumFreeSlots = GetContainerNumFreeSlots or (C_Container and ...)
--
-- On this client (1.14.2, no C_Container) three of them do not exist. The locals were
-- therefore nil, and every sort ended either in "Confused.. Try Again!" — B:Move returns
-- that when GetItemID comes back nil — or in an index error inside IsSpecialtyBag and
-- CanItemGoInBag, which call them unconditionally.
--
-- That is the whole difference between the two clients as far as bag sorting goes, and the
-- cure is to supply what is missing rather than to rewrite the sorter. Which is why this
-- file is FIRST in Load_Bags.xml and touches no module: the shims have to exist before
-- Sort.lua captures them.

----------------------------------------------------------------------------
-- GetContainerItemID(bag, slot)
----------------------------------------------------------------------------
-- The item id is in the link; ElvUI's own ConvertLinkToID parses the same way.
if type(GetContainerItemID) ~= "function" then
  function GetContainerItemID(bag, slot)
    if type(GetContainerItemLink) ~= "function" then return nil end
    local itemLink = GetContainerItemLink(bag, slot)
    if type(itemLink) ~= "string" then return nil end
    return tonumber(itemLink:match("item:(%d+)"))
  end
end

----------------------------------------------------------------------------
-- GetItemFamily(link)
----------------------------------------------------------------------------
-- A container's family is its subclass (0 = plain bag, everything else is a specialty);
-- an ordinary item belongs to no family, which ElvUI reads as "any ordinary bag will do".
-- band(itemFamily, bagFamily) is the only thing done with the result, so one bit per
-- subtype is enough.
if type(GetItemFamily) ~= "function" then
  function GetItemFamily(itemLink)
    if type(itemLink) ~= "string" or type(GetItemInfo) ~= "function" then return nil end
    local _, _, _, _, _, classID, subclassID = GetItemInfo(itemLink)
    if tonumber(classID) == 1 then
      local sub = tonumber(subclassID) or 0
      if sub == 0 then return 0 end
      return 2 ^ sub
    end
    return 0
  end
end

----------------------------------------------------------------------------
-- GetContainerNumFreeSlots(bag)
----------------------------------------------------------------------------
-- Free slots counted directly, and the family taken from the bag item itself.
if type(GetContainerNumFreeSlots) ~= "function" then
  function GetContainerNumFreeSlots(bag)
    local total = 0
    if type(GetContainerNumSlots) == "function" then
      total = tonumber(GetContainerNumSlots(bag)) or 0
    end

    local free = 0
    if type(GetContainerItemLink) == "function" then
      for slot = 1, total do
        local itemLink = GetContainerItemLink(bag, slot)
        if itemLink == nil or itemLink == "" then free = free + 1 end
      end
    end

    local family = 0
    if type(ContainerIDToInventoryID) == "function"
       and type(GetInventoryItemLink) == "function" then
      local inventorySlot = ContainerIDToInventoryID(bag)
      local bagLink = inventorySlot and GetInventoryItemLink("player", inventorySlot)
      if bagLink then family = GetItemFamily(bagLink) or 0 end
    end

    return free, family
  end
end
