local _, S = ...

-- S.WoWVersion() returns the major WoW version number, Classic: 1, TBC: 2, WotlK: 3, etc...
local WoWMajorVersionNumber = tonumber(string.sub(GetBuildInfo(), 1, 2))
-- WoW Forever reports 1.60.x but runs the current retail UI (interface 16xxx), so it takes the
-- retail paths (warbound binding groups and the rest); without this the item list stays empty
local tocVersion = select(4, GetBuildInfo())
if tocVersion >= 16000 and tocVersion < 20000 then
    WoWMajorVersionNumber = 12
end
function S.WoWVersion()
    return WoWMajorVersionNumber
end



S.Versioning = {}

-- Returns true if client is WoW Forever
local forever = GetBuildInfo():sub(1,1) == "1" and tonumber(GetBuildInfo():sub(3,4)) >= 60
function S.Versioning.Forever()
    return forever
end
-- For versions with the modern type of player bank
local useNewBank = true
if NUM_BANKBAGSLOTS then useNewBank = false end
function S.Versioning.ModernBank()
    return useNewBank
end
-- For versions with reagent bag slot
function S.Versioning.ReagentBag()
    return (S.Versioning.Forever() or S.WoWVersion() >= 10)
end
-- For versions which have a built-in bag sorting functions
function S.Versioning.BagSorting()
    return SortBags ~= nil or C_Container.SortBags ~= nil
end
-- For older versions where the Relic equip slot exists
function S.Versioning.RelicSlot()
    return S.WoWVersion() < 4
end
-- For versions where a ranged slot exists, but not relic
function S.Versioning.RangedSlot()
    return S.WoWVersion() < 5
end
-- For versions with profession tools
function S.Versioning.ProfessionTools()
    return INVTYPE_PROFESSION_TOOL and true or false
end
-- For versions with a reagent bank
function S.Versioning.ReagentBank()
    return S.WoWVersion() >= 6
end
-- For versions with an account-wide warband bank
function S.Versioning.Warbands()
    return S.WoWVersion() >= 11
end
-- For versions with a keyring
function S.Versioning.Keyring()
    return S.WoWVersion() <= 3
end
-- For versions with currencies
function S.Versioning.Currencies()
    if C_CurrencyInfo then return true end
    return S.WoWVersion() >= 1
end
-- For versions with equipment sets
function S.Versioning.EquipSets()
    if C_EquipmentSet then return true end
    return S.WoWVersion() >= 3
end
-- For versions with battle pets
function S.Versioning.BattlePets()
    return S.WoWVersion() >= 5
end
-- For versions with mythic+
function S.Versioning.MythicKeystones()
    return S.WoWVersion() >= 7
end
-- For versions with void storage
function S.Versioning.VoidStorage()
    return false
end