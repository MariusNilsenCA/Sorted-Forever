local _, S = ...

--[[ Controller support (WoW Forever's gamepad UI)

In controller mode the game moves its cursor only over windows that its focus manager
(GamepadMode.FrameControlsManager) knows about. Blizzard's own bags announce themselves when they
open; Sorted's window never did, and Sorted parks Blizzard's bag under a hidden frame, so with the
controller there was no bag window to reach at all.

Here Sorted's windows join the focus manager like Blizzard's panels:
- the D-pad moves the cursor (SmartNavigation) over Sorted's buttons, A clicks (picks up / places
  an item), B closes (drops a held item first), LT / RT switch between open windows;
- X uses, equips, opens or sells the item under the cursor (a right-click on it);
- the item list scrolls when the cursor reaches its top or bottom edge (edge targets, below);
- the bags button of the gamepad UI (radial menu and shortcut bar) opens and closes Sorted.

Taint rules, so the game's own controller code keeps working:
- only the functions Blizzard opened to addons are called (FrameShown, FrameHidden,
  HandlePopupShown / Hide, RefreshButtonGroups, SetTargetButtonForFrame,
  SmartNavigation_MarkFrameIgnored, SmartNavigation_RegisterOutgoingDirNavCallback,
  SmartNavigation_AddJumpNavigationOverride and its Clear function), and only out of combat, when
  the game accepts them;
- nothing is written into Blizzard's tables. The fields set here (SmartNavigationCloseHandler,
  FocusGamepad, OnSmartNavSelect...) are on Sorted's own frames, and Blizzard reads them through a
  taint barrier;
- combat: the game refuses those calls in combat, so the windows leave the focus manager when
  combat starts (they stay open for the mouse) and rejoin when it ends.
]]

local GP = {}
S.Gamepad = GP

local FACE_LEFT = _G.GAMEPAD_FACE_LEFT or "PAD3"
local FACE_BOTTOM = _G.GAMEPAD_FACE_BOTTOM or "PAD1"
local FACE_RIGHT = _G.GAMEPAD_FACE_RIGHT or "PAD2"
local FACE_TOP = _G.GAMEPAD_FACE_TOP or "PAD4"
local SHOULDER_LEFT = _G.GAMEPAD_SHOULDER_LEFT or "PADLSHOULDER"
local SHOULDER_RIGHT = _G.GAMEPAD_SHOULDER_RIGHT or "PADRSHOULDER"

local floor, ceil, max, min = math.floor, math.ceil, math.max, math.min
local pairs, ipairs, type, pcall = pairs, ipairs, type, pcall

local function InCombat()
    return InCombatLockdown and InCombatLockdown()
end

local function After(delay, func)
    if C_Timer and C_Timer.After then
        C_Timer.After(delay, func)
    else
        func()
    end
end

-- Whether the game is in controller mode (the gamepad UI)
function GP.IsEnabled()
    local util = _G.InputUtil
    if not (util and util.IsGamepadUIEnabled) then
        return false
    end
    local ok, on = pcall(util.IsGamepadUIEnabled)
    return ok and on == true
end

local function Manager()
    local mode = _G.GamepadMode
    return mode and mode.FrameControlsManager
end

local function Nav()
    return _G.SmartNavigation
end

-- Whether the focus manager lists the frame (nil if that can't be told). Its wrapped functions
-- return nothing when the game refuses the call, so this is how to tell.
local function IsListed(manager, frame)
    local shown = manager.shownFrames
    if type(shown) ~= "table" then
        return nil
    end
    for _, listed in ipairs(shown) do
        if listed == frame then
            return true
        end
    end
    return false
end

function GP.CurrentButton()
    local nav = Nav()
    if not (nav and nav.GetCurrentButton) then
        return nil
    end
    local ok, button = pcall(nav.GetCurrentButton, nav)
    return ok and button or nil
end

-- Whether the controller cursor is on this button
function GP.IsCursorOn(button)
    return button ~= nil and GP.IsEnabled() and GP.CurrentButton() == button
end


--------------------------------------------------------------------------------------------------
-- Lists: rows, scrolling
--------------------------------------------------------------------------------------------------

S.allLists = S.allLists or {}

-- The row frame (an entry or a group heading) holding the frame, and its list
local function RowOf(frame)
    local depth = 0
    while frame and depth < 10 do
        local parent = frame.GetParent and frame:GetParent()
        if not parent then
            return nil
        end
        local list = parent:GetParent()
        if list and list.listFrame == parent and list.entryButtons then
            return frame, list
        end
        frame, depth = parent, depth + 1
    end
end

local function SlotOf(list, row)
    for i, entry in ipairs(list.entryButtons) do
        if entry == row then
            return "entry", i
        end
    end
    for i, heading in ipairs(list.headingButtons) do
        if heading == row then
            return "heading", i
        end
    end
end

local function RowAt(list, kind, index)
    if kind == "entry" then
        return list.entryButtons[index]
    elseif kind == "heading" then
        return list.headingButtons[index]
    end
end

-- How many slots one row of the list takes
local function SlotsPerRow(list, kind)
    if list.gridView and kind == "entry" then
        return list.numEntriesAcross or 1
    end
    return 1
end

-- The panel (a window Sorted shows to the focus manager) holding the frame
local tracked = {} -- frame -> true for popups, false for windows
local function PanelOf(frame)
    local depth = 0
    while frame and depth < 30 do
        if tracked[frame] ~= nil then
            return frame
        end
        frame, depth = frame:GetParent(), depth + 1
    end
end

-- Moves the controller cursor to the button
local function Select(button)
    local nav = Nav()
    local panel = button and PanelOf(button)
    if not (nav and nav.SetTargetButtonForFrame and panel) or InCombat() then
        return
    end
    pcall(nav.SetTargetButtonForFrame, nav, panel, button)
end

local function CanScroll(list, step)
    local _, maxValue = list.scrollBar:GetMinMaxValues()
    if step > 0 then
        return list.scrollPos < (maxValue or 0) - 0.001
    end
    return list.scrollPos > 0.001
end

-- Scrolls the list at once (no smoothing), as its scroll bar's buttons do
local function ScrollTo(list, position)
    local bar = list.scrollBar
    local _, maxValue = bar:GetMinMaxValues()
    position = max(0, min(position, maxValue or 0))
    bar.doSmoothing = false
    bar:SetValue(position)
    if bar.Update then
        bar:Update()
    end
end

-- The shown row button of the list nearest to the point
local function NearestRowButton(list, x, y)
    local best, bestDistance
    for _, rows in ipairs({ list.entryButtons, list.headingButtons }) do
        for _, row in ipairs(rows) do
            local button = row.button
            if button and button:IsVisible() then
                local bx, by = button:GetCenter()
                if bx then
                    local distance = (bx - x) * (bx - x) + (by - y) * (by - y)
                    if not bestDistance or distance < bestDistance then
                        best, bestDistance = button, distance
                    end
                end
            end
        end
    end
    return best
end

-- After a scroll moved the list's contents under the cursor: the cursor goes where the item it
-- was meant to reach is now
local function SelectAfterScroll(list, origin, target)
    if target and target:IsVisible() then
        Select(target)
        return
    end
    local x, y = origin:GetCenter()
    if x then
        Select(NearestRowButton(list, x, y))
    end
end

-- The cursor landed on a row that is cut off by the list's edge: scroll it fully into view
local function EnsureVisible(button)
    if InCombat() or not button:IsVisible() or not GP.IsCursorOn(button) then
        return
    end
    local row, list = RowOf(button)
    if not list or not list:IsVisible() then
        return
    end
    local listFrame = list.listFrame
    local top, bottom = listFrame:GetTop(), listFrame:GetBottom()
    local rowTop, rowBottom, height = row:GetTop(), row:GetBottom(), row:GetHeight()
    if not (top and bottom and rowTop and rowBottom) or not height or height <= 0 then
        return
    end
    local rows = 0
    if rowBottom < bottom - 1 then
        rows = ceil((bottom - rowBottom) / height - 0.01)
    elseif rowTop > top + 1 then
        rows = -ceil((rowTop - top) / height - 0.01)
    end
    if rows == 0 then
        return
    end
    local kind, index = SlotOf(list, row)
    if not kind then
        return
    end
    local before = floor(list.scrollPos)
    local base = rows > 0 and floor(list.scrollPos) or ceil(list.scrollPos)
    ScrollTo(list, base + rows)
    local shift = floor(list.scrollPos) - before
    if shift == 0 then
        return
    end
    local target = RowAt(list, kind, index - shift * SlotsPerRow(list, kind))
    SelectAfterScroll(list, button, target and target.button)
end

-- The cursor left the list at its top or bottom edge while the list can still scroll that way:
-- scroll one row instead, and put the cursor back where it was (now on the next item)
local function OnLeftRow(button, step)
    local _, list = RowOf(button)
    if not list or InCombat() then
        return
    end
    local current = GP.CurrentButton()
    if current and current.isSortedEdge then
        return -- the edge target scrolls (below)
    end
    if current then
        local _, currentList = RowOf(current)
        if currentList == list then
            return -- moved within the list
        end
    end
    if not CanScroll(list, step) then
        return
    end
    After(0, function()
        if InCombat() or not list:IsVisible() then
            return
        end
        local position = step > 0 and floor(list.scrollPos) + 1 or ceil(list.scrollPos) - 1
        ScrollTo(list, position)
        SelectAfterScroll(list, button, button)
    end)
end


-- Scrolling at the edges. The cursor moves only to a button it finds in the direction pressed,
-- and below the list's last full row there is none (the next row is mostly cut off), so the press
-- did nothing. Blizzard lets a button name the button a direction goes to
-- (SmartNavigation_AddJumpNavigationOverride): down on the last full row and up on the first row
-- go to an invisible edge target of the list. If the list can scroll that way, it scrolls one row
-- and the cursor goes back where it was, now on the next item; if not, the cursor goes on to the
-- nearest control beyond the list (search box and column headings above, footer below). The
-- targets stay set; they are set again only when the rows change (resize, layout).

local lastRowButton -- the list button the cursor was on before it reached an edge target

local function OnEdgeSelected(edge)
    After(0, function()
        if InCombat() or GP.CurrentButton() ~= edge then
            return
        end
        local list, origin = edge.list, lastRowButton
        if not origin or select(2, RowOf(origin)) ~= list then
            local x, y = edge:GetCenter()
            origin = x and NearestRowButton(list, x, y)
            if not origin then
                return
            end
        end
        if CanScroll(list, edge.step) then
            local position = edge.step > 0 and floor(list.scrollPos) + 1 or ceil(list.scrollPos) - 1
            ScrollTo(list, position)
            SelectAfterScroll(list, origin, origin)
        else
            -- The list can't scroll further: on to a row still below (above) in the list (at the
            -- end of the list its last row can lie below the row the target is on), else to the
            -- nearest control beyond the list
            Select(GP.FindNextRow(list, origin, edge.step) or GP.FindBeyondList(list, origin, edge.step) or origin)
        end
    end)
end

-- The row button of the list in the next row below (step 1) or above (step -1) the origin that
-- lies fully inside the list, nearest in its row to the origin; or nil
function GP.FindNextRow(list, origin, step)
    local ox, oy = origin:GetCenter()
    local top, bottom = list.listFrame:GetTop(), list.listFrame:GetBottom()
    if not (ox and top and bottom) then
        return nil
    end
    local best, bestDy, bestDx
    for _, rows in ipairs({ list.entryButtons, list.headingButtons }) do
        for _, row in ipairs(rows) do
            local button = row.button
            if button and button ~= origin and button:IsVisible() then
                local x, y = button:GetCenter()
                local buttonTop, buttonBottom = button:GetTop(), button:GetBottom()
                local dy = y and (oy - y) * step
                if dy and dy > 2 and buttonTop and buttonTop <= top + 1 and buttonBottom >= bottom - 1 then
                    local dx = math.abs(x - ox)
                    if not bestDy or dy < bestDy - 2 or (math.abs(dy - bestDy) <= 2 and dx < bestDx) then
                        best, bestDy, bestDx = button, dy, dx
                    end
                end
            end
        end
    end
    return best
end

-- The nearest visible button or edit box of the window beyond the list's edge, in the direction
-- (as the cursor itself would choose: within 45 degrees of straight up / down), or nil
function GP.FindBeyondList(list, origin, step)
    local panel = PanelOf(list)
    local ox, oy = origin:GetCenter()
    local top, bottom = list.listFrame:GetTop(), list.listFrame:GetBottom()
    if not (panel and ox and top and bottom) then
        return nil
    end
    local isIgnored = _G.SmartNavigation_IsFrameIgnored
    local best, bestDistance
    local function Visit(frame)
        if frame == list.listFrame or not frame:IsVisible() then
            return
        end
        if frame:IsObjectType("Button") or frame:IsObjectType("EditBox") then
            local x, y = frame:GetCenter()
            local beyond = y and ((step > 0 and y < bottom) or (step < 0 and y > top))
            if beyond and math.abs(x - ox) <= math.abs(y - oy) then
                local ignored = false
                if isIgnored then
                    local ok, result = pcall(isIgnored, frame)
                    ignored = ok and result
                end
                local distance = (x - ox) * (x - ox) + (y - oy) * (y - oy)
                if not ignored and (not bestDistance or distance < bestDistance) then
                    best, bestDistance = frame, distance
                end
            end
        end
        for _, child in ipairs({ frame:GetChildren() }) do
            Visit(child)
        end
    end
    Visit(panel)
    return best
end

local function CreateEdge(list, step)
    -- Outside Sorted's windows (parent UIParent), so the cursor never finds it by itself; only
    -- the overrides send it there. Invisible, and the mouse goes through it.
    local edge = CreateFrame("Button", nil, UIParent)
    edge:SetSize(2, 2)
    edge:EnableMouse(false)
    if step > 0 then
        edge:SetPoint("BOTTOM", list.listFrame, "BOTTOM", 0, 1)
    else
        edge:SetPoint("TOP", list.listFrame, "TOP", 0, -1)
    end
    edge.list, edge.step, edge.isSortedEdge = list, step, true
    edge.OnSmartNavSelect = OnEdgeSelected
    return edge
end

local function CollectButtons(frame, into, depth)
    if frame:IsObjectType("Button") then
        into[#into + 1] = frame
    end
    if depth < 4 then
        for _, child in ipairs({ frame:GetChildren() }) do
            CollectButtons(child, into, depth + 1)
        end
    end
    return into
end

local UpdateSideways
local appliedOverrides = setmetatable({}, { __mode = "k" }) -- button -> dirKey -> target
local function SetOverride(button, direction, target)
    local applied = appliedOverrides[button] or {}
    appliedOverrides[button] = applied
    if applied[direction.dirKey] == target then
        return
    end
    local ok
    if target then
        ok = pcall(SmartNavigation_AddJumpNavigationOverride, button, direction, target)
    else
        ok = pcall(SmartNavigation_ClearJumpNavigationOverridesInDirection, button, direction)
    end
    if ok then
        applied[direction.dirKey] = target
    end
end

-- Left / right stay in the list: they go to the next button in the same row of the list (the next
-- column of a grid, or the row's other buttons; in the column headings, the next heading), and at
-- the row's end the cursor stays where it is
-- (instead of going wherever the nearest button the other way might be: a heading, the scroll bar)
UpdateSideways = function(list, directions)
    local buttons = {}
    -- The list's rows, and the bar of column headings above it (one more row)
    local rowSets = { list.entryButtons, list.headingButtons }
    if list.head then
        rowSets[#rowSets + 1] = { list.head }
    end
    for _, rows in ipairs(rowSets) do
        for _, row in ipairs(rows) do
            for _, button in ipairs(CollectButtons(row, {}, 0)) do
                local x, y = button:GetCenter()
                local parent = button:GetParent()
                local isHandle = parent and parent.resizeButton == button
                if x and button:IsVisible() and not isHandle then
                    buttons[#buttons + 1] = { button = button, x = x, y = y, h = button:GetHeight() or 0 }
                else
                    SetOverride(button, directions.LEFT, nil)
                    SetOverride(button, directions.RIGHT, nil)
                end
            end
        end
    end
    for _, a in ipairs(buttons) do
        local left, leftDx, right, rightDx
        for _, b in ipairs(buttons) do
            if b ~= a and math.abs(b.y - a.y) <= max(4, min(a.h, b.h) / 2) then
                local dx = b.x - a.x
                if dx > 1 and (not rightDx or dx < rightDx) then
                    right, rightDx = b.button, dx
                elseif dx < -1 and (not leftDx or -dx < leftDx) then
                    left, leftDx = b.button, -dx
                end
            end
        end
        SetOverride(a.button, directions.LEFT, left or a.button)
        SetOverride(a.button, directions.RIGHT, right or a.button)
    end
end

-- Sets the edge overrides on the first and last full rows of the list (out of combat)
local function UpdateEdges(list)
    local directions = _G.SMART_NAV_INPUT_DIRECTION
    if InCombat() or not directions or not _G.SmartNavigation_AddJumpNavigationOverride
        or not _G.SmartNavigation_ClearJumpNavigationOverridesInDirection then
        return
    end
    local first = list.entryButtons[1]
    local rowHeight = first and first:GetHeight()
    local listHeight = list.listFrame:GetHeight()
    if not rowHeight or rowHeight <= 0 or not listHeight or listHeight <= 0 then
        return
    end
    list.gamepadEdgeDown = list.gamepadEdgeDown or CreateEdge(list, 1)
    list.gamepadEdgeUp = list.gamepadEdgeUp or CreateEdge(list, -1)
    local down, up = list.gamepadEdgeDown, list.gamepadEdgeUp
    list.gamepadLastRow = nil
    local lastRow = max(1, floor(listHeight / rowHeight + 0.01))
    list.gamepadLastRow = lastRow
    local across = SlotsPerRow(list, "entry")
    for _, kind in ipairs({ "entry", "heading" }) do
        local rows = kind == "entry" and list.entryButtons or list.headingButtons
        for index, row in ipairs(rows) do
            local rowNumber = kind == "entry" and ceil(index / across) or index
            for _, button in ipairs(CollectButtons(row, {}, 0)) do
                SetOverride(button, directions.DOWN, rowNumber == lastRow and down or nil)
                SetOverride(button, directions.UP, rowNumber == 1 and up or nil)
            end
        end
    end
    UpdateSideways(list, directions)
end

-- The list scrolled or changed: the edges are set again a frame later
local edgesQueued = {}
local function QueueEdges(list)
    if edgesQueued[list] then
        return
    end
    edgesQueued[list] = true
    After(0, function()
        edgesQueued[list] = nil
        if list:IsVisible() and GP.IsEnabled() then
            UpdateEdges(list)
        end
    end)
end

local hookedLists = setmetatable({}, { __mode = "k" })
local function HookList(list)
    if hookedLists[list] then
        return
    end
    hookedLists[list] = true
    hooksecurefunc(list, "UpdateEntryButtons", QueueEdges)
    if type(list.PositionColumns) == "function" then
        hooksecurefunc(list, "PositionColumns", QueueEdges) -- the column headings moved
    end
    list.listFrame:HookScript("OnSizeChanged", function()
        QueueEdges(list)
    end)
end


--------------------------------------------------------------------------------------------------
-- X: use the item under the cursor
--------------------------------------------------------------------------------------------------

-- Whether the button is the item button of a row in one of Sorted's item lists
function GP.IsItemButton(button)
    if type(button) ~= "table" or not button.GetName then
        return false
    end
    local row, list = RowOf(button)
    return row ~= nil and list.itemButtonTemplate ~= nil and row.button == button and row.bag ~= nil
end

-- X is bound (an override binding, as a key binding would be) to a click on Sorted's own secure
-- "use item" button while one of Sorted's windows has the controller's focus. That button is the
-- game's SecureActionButtonTemplate with type "item": the game itself uses the bag slot under the
-- cursor, so a protected item (the Hearthstone, a toy, a quest item) can never be blocked by taint
-- picked up anywhere in Sorted or another addon. Only at a merchant, bank, mailbox, auction house
-- and the like, where a right-click does something else (sell, deposit, attach, post), does the
-- button pass the click on to the item button, exactly like a mouse right-click.
local binder = CreateFrame("Frame")
local boundButton, boundAction
local MORE_BUTTON = "SortedGamepadMoreActionsButton"
local USE_BUTTON = "SortedGamepadUseButton"
local USE_ACTION = "CLICK " .. USE_BUTTON .. ":RightButton"

-- On a bag button in the footer, X empties that bag into the others (as a right-click does)
local EMPTY_BAG_BUTTON = "SortedGamepadEmptyBagButton"
local EMPTY_BAG_ACTION = "CLICK " .. EMPTY_BAG_BUTTON .. ":LeftButton"
local function IsBagButton(button)
    for _, bag in ipairs(S.primaryItemList and S.primaryItemList.containerButtons or {}) do
        if bag == button then
            return true
        end
    end
    return false
end
do
    local button = CreateFrame("Button", EMPTY_BAG_BUTTON, UIParent)
    button:SetSize(1, 1)
    button:SetPoint("TOPLEFT", UIParent, "BOTTOMRIGHT", 10, -10) -- off screen
    button:EnableMouse(false)
    button:RegisterForClicks("AnyUp")
    button:SetScript("OnClick", function()
        local current = GP.CurrentButton()
        if IsBagButton(current) and current.containerID and not InCombat() then
            S.Utils.EmptyBag(current.containerID)
        end
    end)
end
local moreActionsButton -- created below: Y clicks it to open the item's menu

-- Windows in which a right-click on a bag item does something other than use it
local SPECIAL_FRAMES = {
    "MerchantFrame", "BankFrame", "GuildBankFrame", "MailFrame", "SendMailFrame", "TradeFrame",
    "AuctionHouseFrame", "AuctionFrame", "AzeriteRespecFrame", "RuneforgeFrame", "ItemUpgradeFrame",
    "ObliterumForgeFrame", "ChallengesKeystoneFrame", "ScrappingMachineFrame", "ItemInteractionFrame",
    "ItemSocketingFrame", "CollectionsJournal", "VoidStorageFrame", "AccountBankPanel",
}
function GP.RightClickIsSpecial()
    for _, name in ipairs(SPECIAL_FRAMES) do
        local frame = _G[name]
        if type(frame) == "table" and frame.IsShown and frame:IsShown() then
            return true
        end
    end
    if (SpellIsTargeting and SpellIsTargeting()) or (CursorHasItem and CursorHasItem()) then
        return true
    end
    return false
end

-- The bag and slot an item button shows, or nil
function GP.BagSlotOf(button)
    if not button then
        return nil
    end
    local okBag, bag = pcall(button.GetBagID, button)
    local slot = button.GetID and button:GetID()
    if okBag and type(bag) == "number" and type(slot) == "number" and slot > 0 then
        return bag, slot
    end
end

-- The secure button X clicks is pointed at the item under the cursor ahead of time: when the cursor
-- moves (Bind, below) and a few times a second while X is bound, as windows such as the merchant
-- open and close. Never from the click itself: a PreClick script of Sorted's ran inside the game's
-- secure item use, so the use, and what the game did during it (its buff bar refreshing when the
-- item gave a buff), counted as Sorted's, and in combat the buff bar then failed on hidden values
-- ("attempt to compare ... a secret number value, while execution tainted by 'Sorted'").
local useButton = CreateFrame("Button", USE_BUTTON, UIParent, "SecureActionButtonTemplate")
useButton:SetSize(1, 1)
useButton:SetPoint("TOPLEFT", UIParent, "BOTTOMRIGHT", 10, -10) -- off screen
useButton:EnableMouse(false)
useButton:RegisterForClicks("AnyUp", "AnyDown") -- the template acts on one of them, per the game's setting
useButton:SetAttribute("type", nil)
local useType, useValue -- what the button is set to now (attributes are only written on a change)
-- Mage scrolls (WoW Forever): X casts Comprehend Scroll on them, as the Scroll Click addon does for
-- Blizzard's bags. The secure button casts the spell, then the game targets the bag slot with it
-- (the template's target-bag and target-slot). Item IDs from Scroll Click's list.
local COMPREHEND_SCROLL = 1296017
local MAGE_SCROLLS = {
    [211780] = true, [211784] = true, [211785] = true, [211786] = true, [211787] = true,
    [211853] = true, [211854] = true, [211855] = true, [213543] = true, [213544] = true,
    [213545] = true, [213546] = true, [213547] = true, [281015] = true, [281016] = true,
    [281017] = true, [281018] = true,
}
local function IsMageScroll(bag, slot)
    if select(2, UnitClass("player")) ~= "MAGE" then return false end
    if not (C_SpellBook and C_SpellBook.IsSpellKnown and C_SpellBook.IsSpellKnown(COMPREHEND_SCROLL)) then return false end
    local info = C_Container and C_Container.GetContainerItemInfo and C_Container.GetContainerItemInfo(bag, slot)
    return info ~= nil and MAGE_SCROLLS[info.itemID] == true and not info.isLocked
end
function GP.PrepareUseButton()
    if InCombat() then
        return
    end
    local wantType, wantValue
    local button = boundButton
    if button and GP.IsItemButton(button) and button:IsVisible() then
        if GP.RightClickIsSpecial() then
            wantType, wantValue = "click", button
        else
            local bag, slot = GP.BagSlotOf(button)
            if bag and IsMageScroll(bag, slot) then
                wantType, wantValue = "spell", bag .. " " .. slot
            elseif bag then
                wantType, wantValue = "item", bag .. " " .. slot
            end
        end
    end
    if wantType == useType and wantValue == useValue then
        return
    end
    useType, useValue = wantType, wantValue
    useButton:SetAttribute("type", nil)
    useButton:SetAttribute("item", wantType == "item" and wantValue or nil)
    useButton:SetAttribute("clickbutton", wantType == "click" and wantValue or nil)
    local spellBag, spellSlot
    if wantType == "spell" then spellBag, spellSlot = wantValue:match("^(%S+) (%S+)$") end
    useButton:SetAttribute("spell", spellBag and COMPREHEND_SCROLL or nil)
    useButton:SetAttribute("target-bag", spellBag and tonumber(spellBag) or nil)
    useButton:SetAttribute("target-slot", spellSlot and tonumber(spellSlot) or nil)
    useButton:SetAttribute("type", wantType)
end
-- Keeps it current while X is bound (a merchant opening turns "use" into "sell", for example)
local useRefreshElapsed = 0
useButton:SetScript("OnUpdate", function(_, elapsed)
    useRefreshElapsed = useRefreshElapsed + elapsed
    if useRefreshElapsed >= 0.1 then
        useRefreshElapsed = 0
        GP.PrepareUseButton()
    end
end)

local function UseTarget()
    if not GP.IsEnabled() then
        return nil
    end
    local manager = Manager()
    if not (manager and manager.isUIFocused and manager.focusedFrame == S.primaryFrame) then
        return nil
    end
    local button = GP.CurrentButton()
    if GP.IsItemButton(button) and button:IsVisible() and S.IsPlayingCharacterSelected() then
        return button
    end
    if GP.IsColumnHeading(button) and button:IsVisible() then
        return button
    end
    if IsBagButton(button) and button:IsVisible() and S.IsPlayingCharacterSelected() then
        return button
    end
end

-- Whether the button is one of the column headings above a list (Y opens their menu)
function GP.IsColumnHeading(button)
    local list = type(button) == "table" and button.list
    return type(list) == "table" and type(list.columnHeadings) == "table" and button.key ~= nil
        and list.columnHeadings[button.key] == button
end

-- On an item: X uses it, Y opens its menu. On a column heading: Y opens the headings' menu.
local function Bind(button)
    ClearOverrideBindings(binder)
    boundButton, boundAction = nil, nil
    if not button then
        GP.PrepareUseButton()
        return
    end
    if GP.IsItemButton(button) then
        local name = button:GetName()
        if not name then
            return
        end
        SetOverrideBindingClick(binder, true, FACE_LEFT, USE_BUTTON, "RightButton")
        boundAction = USE_ACTION
    elseif IsBagButton(button) then
        SetOverrideBindingClick(binder, true, FACE_LEFT, EMPTY_BAG_BUTTON, "LeftButton")
        boundAction = EMPTY_BAG_ACTION
    end
    SetOverrideBindingClick(binder, true, FACE_TOP, MORE_BUTTON, "LeftButton")
    boundButton = button
    GP.PrepareUseButton()
end

-- RB / LB: the cursor jumps to the category buttons / back to the items, while the bag window has
-- the controller's focus (cursor anywhere in it)
local shoulderBinder = CreateFrame("Frame")
local shoulderBound = false
local CATEGORIES_BUTTON, ITEMS_BUTTON = "SortedGamepadCategoriesButton", "SortedGamepadItemsButton"
local CLEANUP_BUTTON, CLEANUP_KEY = "SortedGamepadCleanupButton", "PADRSTICK"
local CLEANUP_HOLD = 0.6 -- seconds the right stick is held down before the bags are cleaned up

-- Pressing the right stick turns Combine Stacks on or off. Holding it down cleans up the bags
-- (the game's bag sort, as the default bags' Clean Up button) instead.
do
    local button = CreateFrame("Button", CLEANUP_BUTTON, UIParent)
    button:SetSize(1, 1)
    button:SetPoint("TOPLEFT", UIParent, "BOTTOMRIGHT", 10, -10) -- off screen
    button:EnableMouse(false)
    button:RegisterForClicks("AnyDown", "AnyUp")

    -- A bar that fills while the stick is held, under the bag window (shown after a moment, so a
    -- press doesn't flash it)
    local SHOW_AFTER = 0.12
    local bar = CreateFrame("StatusBar", nil, S.primaryFrame)
    bar:SetSize(220, 14)
    bar:SetPoint("BOTTOM", S.primaryFrame, "BOTTOM", 0, 40)
    bar:SetFrameStrata("DIALOG")
    bar:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
    bar:SetStatusBarColor(1, 0.82, 0)
    bar:SetMinMaxValues(0, 1)
    local back = bar:CreateTexture(nil, "BACKGROUND")
    back:SetPoint("TOPLEFT", -2, 2)
    back:SetPoint("BOTTOMRIGHT", 2, -2)
    back:SetColorTexture(0, 0, 0, 0.75)
    local label = bar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    label:SetPoint("CENTER")
    label:SetText("Hold to clean up bags")
    bar:Hide()
    -- A ring that fills around the right stick's icon in the legend (GP.cleanupIcon, set when the
    -- legend is made); without the legend the bar above shows instead
    local RING_TEXTURE = "Interface\\AddOns\\Sorted\\Textures\\Gamepad-HoldRing"
    local ring, ringTrack
    local function Ring()
        local icon = GP.cleanupIcon
        if not icon then
            return nil
        end
        if not ring then
            ring = CreateFrame("Cooldown", nil, icon, "CooldownFrameTemplate")
            ring:SetSize(34, 34)
            ring:SetPoint("CENTER", icon, "CENTER")
            ring:SetFrameLevel(icon:GetFrameLevel() + 5)
            ring:SetHideCountdownNumbers(true)
            ring:SetDrawBling(false)
            ring:SetDrawEdge(false)
            ring:SetReverse(true)
            ring:SetUseCircularEdge(true)
            ring:SetSwipeTexture(RING_TEXTURE)
            ring:SetSwipeColor(1, 0.82, 0, 1)
            -- The empty ring with its black edges, over the gold, shown while the stick is held;
            -- the gold fills the band between the edges
            local border = CreateFrame("Frame", nil, icon)
            border:SetAllPoints(ring)
            border:SetFrameLevel(ring:GetFrameLevel() + 2)
            ringTrack = border:CreateTexture(nil, "OVERLAY")
            ringTrack:SetTexture(RING_TEXTURE .. "-Border")
            ringTrack:SetAllPoints()
            ringTrack:Hide()
        end
        return ring
    end
    local ringStarted = false

    local heldSince
    local ticker = CreateFrame("Frame", nil, UIParent)
    ticker:Hide()
    ticker:SetScript("OnUpdate", function()
        local held = heldSince and GetTime() - heldSince
        if not held then
            ticker:Hide()
            bar:Hide()
            return
        end
        if held >= SHOW_AFTER then
            local r = Ring()
            if r and GP.cleanupIcon:IsVisible() then
                if not ringStarted then
                    ringStarted = true
                    ringTrack:Show()
                    r:SetCooldown(heldSince + SHOW_AFTER, CLEANUP_HOLD - SHOW_AFTER)
                end
            else
                bar:SetValue(math.min(1, (held - SHOW_AFTER) / (CLEANUP_HOLD - SHOW_AFTER)))
                bar:Show()
            end
        end
    end)
    local function StopBar()
        heldSince = nil
        if ring then
            ring:Clear()
            ringTrack:Hide()
        end
        ringStarted = false
        bar:Hide()
        ticker:Hide()
    end

    local timer
    button:SetScript("OnClick", function(_, _, down)
        StopBar()
        if timer then
            timer:Cancel()
            timer = nil
            if not down then
                -- Let go before the hold time: a press
                local on = S.Settings.Get("combineStacks") == 1
                S.Settings.Set("combineStacks", on and 0 or 1)
                PlaySound(SOUNDKIT and SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON or 856)
            end
        end
        if down then
            heldSince = GetTime()
            bar:SetValue(0)
            ticker:Show()
            timer = C_Timer.NewTimer(CLEANUP_HOLD, function()
                timer = nil
                StopBar()
                if InCombat() or not S.primaryFrame:IsVisible() then
                    return
                end
                local sort = (C_Container and C_Container.SortBags) or _G.SortBags
                if sort then
                    sort()
                    PlaySound(SOUNDKIT and SOUNDKIT.UI_BAG_SORTING_01 or 140585)
                end
            end)
        end
    end)
end

local function ShoulderWanted()
    if not GP.IsEnabled() then
        return false
    end
    local manager = Manager()
    return manager ~= nil and manager.isUIFocused == true and manager.focusedFrame == S.primaryFrame
        and S.primaryFrame:IsVisible()
end

local function BindShoulders(want)
    ClearOverrideBindings(shoulderBinder)
    shoulderBound = false
    if want then
        SetOverrideBindingClick(shoulderBinder, true, SHOULDER_RIGHT, CATEGORIES_BUTTON, "LeftButton")
        SetOverrideBindingClick(shoulderBinder, true, SHOULDER_LEFT, ITEMS_BUTTON, "LeftButton")
        SetOverrideBindingClick(shoulderBinder, true, CLEANUP_KEY, CLEANUP_BUTTON, "LeftButton")
        shoulderBound = true
    end
end

function GP.UpdateUseBinding()
    if InCombat() then
        return
    end
    local wantShoulders = ShoulderWanted()
    if wantShoulders ~= shoulderBound then
        BindShoulders(wantShoulders)
    end
    local button = UseTarget()
    if button ~= boundButton then
        Bind(button)
    end
end

local function ScheduleUseBinding()
    After(0, GP.UpdateUseBinding)
end

-- The game's binding manager sets its own pad bindings (owner UIParent) as windows gain and lose
-- focus. When it takes X while ours is wanted, X is taken back a frame later.
local reclaimQueued = false
local function Reclaim()
    reclaimQueued = false
    if InCombat() then
        return
    end
    if shoulderBound and (GetBindingAction(SHOULDER_RIGHT, true) ~= "CLICK " .. CATEGORIES_BUTTON .. ":LeftButton"
        or GetBindingAction(SHOULDER_LEFT, true) ~= "CLICK " .. ITEMS_BUTTON .. ":LeftButton"
        or GetBindingAction(CLEANUP_KEY, true) ~= "CLICK " .. CLEANUP_BUTTON .. ":LeftButton") then
        BindShoulders(true)
    end
    if not boundButton then
        return
    end
    if (boundAction and GetBindingAction(FACE_LEFT, true) ~= boundAction)
        or GetBindingAction(FACE_TOP, true) ~= "CLICK " .. MORE_BUTTON .. ":LeftButton" then
        Bind(boundButton)
    end
end
local function OnOverrideBinding(owner, _, key)
    local ours = ((key == FACE_LEFT and boundAction) or (key == FACE_TOP and boundButton))
        or ((key == SHOULDER_LEFT or key == SHOULDER_RIGHT or key == CLEANUP_KEY) and shoulderBound)
    if owner == UIParent and ours and not reclaimQueued then
        reclaimQueued = true
        After(0, Reclaim)
    end
end
hooksecurefunc("SetOverrideBinding", OnOverrideBinding)
hooksecurefunc("SetOverrideBindingClick", OnOverrideBinding)


-- Y: the item's menu (Bind to Action Bar, Destroy, Share in chat, Split stack).
-- The game's own controller windows, started from an addon's code, push their key sets onto the
-- game's controller binding stack marked as the addon's, and later the game's radial menu and
-- action bars can be blocked ("Sorted tried to call the protected function
-- SetPreferredGamepadInteractTarget") until a reload. So Split stack uses Sorted's own small window,
-- and Bind to Action Bar Sorted's own button picker (below), never the game's action bar editor.
local OpenSplitWindow -- defined below
local OpenBindPicker -- defined below

local function ItemOf(button)
    local row = RowOf(button)
    local bag, slot = row and row.bag, row and row.slot
    if not (bag and slot and C_Container and C_Container.GetContainerItemInfo) then
        return nil
    end
    local info = C_Container.GetContainerItemInfo(bag, slot)
    if not info then
        return nil
    end
    return bag, slot, info
end

-- Replacing an equipped bag with a bag from the bags (Y menu on the new bag): the old bag is
-- emptied into the others, the new bag goes into its slot, and the old bag into a free slot.
local function FindItemByGUID(guid)
    for bag = 0, NUM_BAG_SLOTS or 4 do
        for slot = 1, C_Container.GetContainerNumSlots(bag) or 0 do
            local location = ItemLocation:CreateFromBagAndSlot(bag, slot)
            if location:IsValid() and C_Item.GetItemGUID(location) == guid then
                return bag, slot
            end
        end
    end
end
function GP.ReplaceBag(guid, container)
    if InCombat() or GetCursorInfo() then
        return
    end
    local inventoryID = C_Container.ContainerIDToInventoryID(container)
    if GetInventoryItemID("player", inventoryID) then
        S.Utils.EmptyBag(container)
    end
    After(0.4, function()
        if InCombat() or GetCursorInfo() then
            return
        end
        local size = GetInventoryItemID("player", inventoryID) and C_Container.GetContainerNumSlots(container) or 0
        for slot = 1, size do
            if C_Container.GetContainerItemInfo(container, slot) then
                UIErrorsFrame:AddExternalErrorMessage(S.Localize("WARNING_BAG_COULDNT_EMPTY"))
                return -- no room for the old bag's items
            end
        end
        local bag, slot = FindItemByGUID(guid)
        if not bag then
            return
        end
        C_Container.PickupContainerItem(bag, slot)
        PickupInventoryItem(inventoryID)
        After(0.2, GP.DropCursorItemInBags)
    end)
end
local function ReplaceBagActions(bag, slot, info, actions)
    local itemID = info.itemID
    local equipLoc = itemID and select(4, C_Item.GetItemInfoInstant(itemID))
    if info.isLocked or not (equipLoc == "INVTYPE_BAG" or equipLoc == "INVTYPE_QUIVER") then
        return
    end
    local location = ItemLocation:CreateFromBagAndSlot(bag, slot)
    local guid = location:IsValid() and C_Item.GetItemGUID(location)
    if not guid then
        return
    end
    -- Every equipped bag slot, in a submenu. (A new bag lying in the bag it replaces is moved
    -- out with the rest, and found again by its GUID.)
    local choices = {}
    for container = 1, NUM_BAG_SLOTS or 4 do
        local equipped = GetInventoryItemID("player", C_Container.ContainerIDToInventoryID(container))
        local name = equipped and C_Item.GetItemNameByID(equipped)
        table.insert(choices, {
            label = container .. ". " .. (name or "Empty bag slot"),
            func = function()
                GP.ReplaceBag(guid, container)
            end,
        })
    end
    table.insert(actions, {
        label = "Replace bag  >",
        func = function()
            After(0, function()
                GP.ShowActionsMenu(GP.menuButton, choices)
            end)
        end,
    })
end

function GP.ItemActions(button)
    local bag, slot, info = ItemOf(button)
    if not bag then
        return {}
    end
    local actions = {}
    ReplaceBagActions(bag, slot, info, actions)
    local itemID = info.itemID
    if itemID and GP.CanBindItems() and C_Item and C_Item.IsUsableItem
        and C_Item.IsUsableItem(itemID) and not GetCursorInfo() then
        table.insert(actions, {
            label = _G.CONTEXT_ACTION_LABEL_BIND_TO_GAMEPAD_ACTION_BAR or "Bind to Action Bar",
            func = function()
                OpenBindPicker(button, itemID)
            end,
        })
    end
    if not info.isLocked and C_Item and C_Item.ConfirmDeleteItem then
        table.insert(actions, {
            label = _G.CONTEXT_ACTION_LABEL_DESTROY_ITEM or DELETE or "Destroy",
            isDestructive = true,
            func = function()
                local location = ItemLocation:CreateFromBagAndSlot(bag, slot)
                local guid = location and location:IsValid() and C_Item.GetItemGUID(location)
                if guid then
                    C_Item.ConfirmDeleteItem(guid)
                end
            end,
        })
    end
    local link = info.hyperlink or C_Container.GetContainerItemLink(bag, slot)
    if link then
        table.insert(actions, {
            label = _G.SHARE_IN_CHAT or "Share in Chat",
            func = function()
                local util = _G.ChatFrameUtil
                if util and util.InsertLink then
                    if not util.InsertLink(link) then
                        util.OpenChat(link)
                    end
                elseif _G.ChatEdit_InsertLink then
                    if not _G.ChatEdit_InsertLink(link) then
                        _G.ChatFrame_OpenChat(link)
                    end
                end
            end,
        })
    end
    local count = info.stackCount or 0
    if count > 1 and not info.isLocked and not GetCursorInfo() and C_Container.SplitContainerItem then
        table.insert(actions, {
            label = _G.CONTEXT_ACTION_LABEL_SPLIT_ITEM_STACK or "Split Stack",
            func = function()
                OpenSplitWindow(button, bag, slot, info.itemID, count)
            end,
        })
    end
    return actions
end

-- Split stack: Sorted's own small window. -10 / -1 / +1 / +10 change the amount, Split takes that
-- many off the stack onto the cursor (as the game's split window does), Cancel or B closes.
local splitWindow
local SPLIT_STEPS = { -10, -1, 1, 10 }
local SPLIT_WIDTH, SPLIT_BUTTON_HEIGHT = 216, 24

local function SplitButton(parent, name, label, width)
    local ok, button = pcall(CreateFrame, "Button", name, parent, "UIPanelButtonTemplate")
    if not ok or not button then
        button = CreateFrame("Button", name, parent)
        local text = button:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        text:SetPoint("CENTER")
        button:SetFontString(text)
        button:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    end
    button:SetSize(width, SPLIT_BUTTON_HEIGHT)
    button:SetText(label)
    button:RegisterForClicks("LeftButtonUp")
    return button
end

local function UpdateSplitWindow(window)
    window.amountText:SetText(window.amount .. " / " .. window.count)
end

local function SplitStillValid(window)
    local info = C_Container.GetContainerItemInfo(window.bag, window.slot)
    return info and info.itemID == window.itemID and (info.stackCount or 0) > window.amount
        and not info.isLocked and not GetCursorInfo()
end

local function CreateSplitWindow()
    local ok, window = pcall(CreateFrame, "Frame", "SortedGamepadSplitWindow", UIParent, "TooltipBackdropTemplate")
    if not ok or not window then
        window = CreateFrame("Frame", "SortedGamepadSplitWindow", UIParent)
        local background = window:CreateTexture(nil, "BACKGROUND")
        background:SetAllPoints()
        background:SetColorTexture(0, 0, 0, 0.9)
    end
    window:SetFrameStrata("FULLSCREEN_DIALOG")
    window:SetToplevel(true)
    window:SetClampedToScreen(true)
    window:EnableMouse(true)
    window:SetSize(SPLIT_WIDTH, 3 * SPLIT_BUTTON_HEIGHT + 48)
    window:Hide()

    local title = window:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    title:SetPoint("TOP", 0, -10)
    title:SetText(_G.CONTEXT_ACTION_LABEL_SPLIT_ITEM_STACK or "Split Stack")
    local amountText = window:CreateFontString(nil, "OVERLAY", "GameFontHighlightLarge")
    amountText:SetPoint("TOP", title, "BOTTOM", 0, -6)
    window.amountText = amountText

    window.stepButtons = {}
    local stepWidth = (SPLIT_WIDTH - 20 - 3 * 4) / 4
    for index, step in ipairs(SPLIT_STEPS) do
        local label = step > 0 and ("+" .. step) or tostring(step)
        local button = SplitButton(window, "SortedGamepadSplitStep" .. index, label, stepWidth)
        button:SetPoint("TOPLEFT", window, "TOPLEFT", 10 + (index - 1) * (stepWidth + 4), -54)
        button:SetScript("OnClick", function()
            window.amount = math.max(1, math.min(window.count - 1, window.amount + step))
            UpdateSplitWindow(window)
        end)
        window.stepButtons[index] = button
    end

    local halfWidth = (SPLIT_WIDTH - 20 - 4) / 2
    local okButton = SplitButton(window, "SortedGamepadSplitOkay", "Split", halfWidth)
    okButton:SetPoint("TOPLEFT", window, "TOPLEFT", 10, -54 - SPLIT_BUTTON_HEIGHT - 6)
    okButton:SetScript("OnClick", function()
        local valid = SplitStillValid(window)
        local bag, slot, amount = window.bag, window.slot, window.amount
        window:Hide()
        if valid and not InCombat() then
            C_Container.SplitContainerItem(bag, slot, amount)
        end
    end)
    window.okButton = okButton
    local cancelButton = SplitButton(window, "SortedGamepadSplitCancel", _G.CANCEL or "Cancel", halfWidth)
    cancelButton:SetPoint("LEFT", okButton, "RIGHT", 4, 0)
    cancelButton:SetScript("OnClick", function()
        window:Hide()
    end)
    window.cancelButton = cancelButton

    window:SetScript("OnShow", function()
        if GameTooltip then
            GameTooltip:Hide()
        end
    end)
    -- Closed, the cursor goes back to the item it was opened on
    window:SetScript("OnHide", function(self)
        local anchor = self.anchor
        self.anchor = nil
        if anchor then
            After(0, function()
                if not InCombat() and anchor:IsVisible() then
                    Select(anchor)
                end
            end)
        end
    end)
    GP.Track(window, true, function(self)
        self:Hide()
        return true
    end)
    return window
end

OpenSplitWindow = function(button, bag, slot, itemID, count)
    if InCombat() or count < 2 then
        return
    end
    splitWindow = splitWindow or CreateSplitWindow()
    local window = splitWindow
    if window:IsShown() then
        window:Hide()
    end
    window.bag, window.slot, window.itemID, window.count = bag, slot, itemID, count
    window.amount = math.max(1, math.floor(count / 2))
    UpdateSplitWindow(window)
    window:ClearAllPoints()
    local x = button:GetCenter()
    if x and UIParent:GetWidth() and x > UIParent:GetWidth() / 2 then
        window:SetPoint("TOPRIGHT", button, "TOPLEFT", -4, 0)
    else
        window:SetPoint("TOPLEFT", button, "TOPRIGHT", 4, 0)
    end
    window.anchor = button
    window:Show()
    -- Shown, the window is listed with the focus manager; the cursor starts on Split
    After(0, function()
        if window:IsShown() then
            Select(window.okButton)
        end
    end)
end

-- Bind to Action Bar: Sorted's own button picker (the idea and the slot lookup come from BagPad, by
-- Chris, MIT licence). It names the item and waits for a controller button: the button pressed
-- (with LT, RT or both held for the other bars) gets the item, which is placed straight into that
-- button's action slot (PlaceAction), as dragging it there with the mouse would. B with no trigger
-- held cancels. The keys are read by a frame of Sorted's own (OnGamePadButtonDown) and the picker
-- is not shown to the focus manager, so none of the game's controller code runs from Sorted's.
local BIND_ACTION_BUTTONS = 8
local BIND_BARS = { none = "topBar", lt = "leftBar", rt = "rightBar", both = "bottomBar" }
local TRIGGER_LEFT = _G.GAMEPAD_TRIGGER_LEFT or "PADLTRIGGER"
local TRIGGER_RIGHT = _G.GAMEPAD_TRIGGER_RIGHT or "PADRTRIGGER"
-- Keys the picker keeps from the game while it is open (besides the action buttons' keys)
local BIND_MODAL_KEYS = { "PAD1", "PAD2", "PAD3", "PAD4", "PAD5", "PAD6", "PADDUP", "PADDDOWN",
    "PADDLEFT", "PADDRIGHT", "PADLSHOULDER", "PADRSHOULDER", TRIGGER_LEFT, TRIGGER_RIGHT,
    "PADLSTICK", "PADRSTICK", "PADBACK", "PADFORWARD" }
local BIND_WIDTH, BIND_PAD, BIND_ICON = 300, 12, 32
local bindPicker

local function GamepadActionBars()
    local main = _G.GamepadMainActionBarFrame
    local unit = main and main.PageUnit
    return unit and unit.actionBars
end

function GP.CanBindItems()
    return GamepadActionBars() ~= nil and PlaceAction ~= nil and C_Item and C_Item.PickupItem ~= nil
end

local function KeyName(key)
    local text = GetBindingText and GetBindingText(key)
    if text and text ~= "" then
        return text
    end
    return key
end

local function BindModifier(picker)
    local lt, rt = picker.held[TRIGGER_LEFT], picker.held[TRIGGER_RIGHT]
    if lt and rt then
        return "both"
    end
    return lt and "lt" or (rt and "rt" or "none")
end

-- The action slot of the action button `index` (1-8) on the bar the held triggers choose
local function BindSlot(picker, index)
    local bars = GamepadActionBars()
    local bar = bars and bars[BIND_BARS[BindModifier(picker)]]
    local buttons = bar and bar.actionButtons
    local button = buttons and buttons[index]
    local slot = button and button.GetID and button:GetID()
    if slot and slot > 0 then
        return slot
    end
end

local function UpdateBindPicker(picker)
    local modifier = BindModifier(picker)
    local lt, rt = KeyName(TRIGGER_LEFT), KeyName(TRIGGER_RIGHT)
    local bar = ({ lt = lt, rt = rt, both = lt .. " + " .. rt })[modifier] or "no trigger held"
    picker.barText:SetText("Bar: " .. bar)
    local height = BIND_PAD + BIND_ICON + 10 + picker.text:GetStringHeight() + 8
        + picker.barText:GetStringHeight()
    if (picker.note:GetText() or "") ~= "" then
        height = height + 8 + picker.note:GetStringHeight()
    end
    picker:SetHeight(height + BIND_PAD)
end

local function PlaceItem(itemID, slot)
    if C_GamepadUI and C_GamepadUI.IsValidGamepadActionStorageSlotIndex
        and not C_GamepadUI.IsValidGamepadActionStorageSlotIndex(slot) then
        return false
    end
    ClearCursor()
    C_Item.PickupItem(itemID)
    if not GetCursorInfo() then
        return false
    end
    PlaceAction(slot)
    ClearCursor()
    local kind, id = GetActionInfo(slot)
    return kind == "item" and id == itemID
end

local function BindPress(picker, key)
    if InCombat() then
        picker:Hide()
        return
    end
    local modifier = BindModifier(picker)
    local index = picker.keys[key]
    local slot = index and BindSlot(picker, index)
    if key == FACE_RIGHT and modifier == "none" and not slot then
        picker:Hide()
        return
    end
    if not index then
        return -- not an action button: kept from the game while the picker is open
    end
    if not slot then
        picker.note:SetText("That button is kept for the game's own actions. Try another, or hold a trigger.")
        UpdateBindPicker(picker)
        return
    end
    local itemID = picker.itemID
    if PlaceItem(itemID, slot) then
        local prefix = ({ lt = KeyName(TRIGGER_LEFT) .. " + ", rt = KeyName(TRIGGER_RIGHT) .. " + ",
            both = KeyName(TRIGGER_LEFT) .. " + " .. KeyName(TRIGGER_RIGHT) .. " + " })[modifier] or ""
        local name = C_Item.GetItemInfo(itemID) or "The item"
        print("|cff00ccffSorted:|r " .. name .. " is now on " .. prefix .. KeyName(key) .. ".")
        picker:Hide()
    else
        picker.note:SetText("The game didn't take it there. Try another button.")
        UpdateBindPicker(picker)
    end
end

local function SetPropagate(frame, propagate)
    if not InCombat() then
        frame:SetPropagateKeyboardInput(propagate)
    end
end

local function CreateBindPicker()
    local ok, picker = pcall(CreateFrame, "Frame", "SortedGamepadBindPicker", UIParent, "TooltipBackdropTemplate")
    if not ok or not picker then
        picker = CreateFrame("Frame", "SortedGamepadBindPicker", UIParent)
        local background = picker:CreateTexture(nil, "BACKGROUND")
        background:SetAllPoints()
        background:SetColorTexture(0, 0, 0, 0.9)
    end
    picker:SetFrameStrata("FULLSCREEN_DIALOG")
    picker:SetToplevel(true)
    picker:SetClampedToScreen(true)
    picker:EnableMouse(true)
    picker:SetWidth(BIND_WIDTH)
    picker:Hide()
    picker.held, picker.keys = {}, {}

    local icon = picker:CreateTexture(nil, "ARTWORK")
    icon:SetSize(BIND_ICON, BIND_ICON)
    icon:SetPoint("TOPLEFT", BIND_PAD, -BIND_PAD)
    icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
    picker.icon = icon
    local name = picker:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    name:SetPoint("LEFT", icon, "RIGHT", 10, 0)
    name:SetPoint("RIGHT", picker, "RIGHT", -BIND_PAD, 0)
    name:SetJustifyH("LEFT")
    name:SetWordWrap(false)
    picker.name = name
    local text = picker:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    text:SetPoint("TOPLEFT", BIND_PAD, -(BIND_PAD + BIND_ICON + 10))
    text:SetPoint("RIGHT", picker, "RIGHT", -BIND_PAD, 0)
    text:SetJustifyH("LEFT")
    text:SetSpacing(3)
    picker.text = text
    local barText = picker:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    barText:SetPoint("TOPLEFT", text, "BOTTOMLEFT", 0, -8)
    barText:SetPoint("RIGHT", picker, "RIGHT", -BIND_PAD, 0)
    barText:SetJustifyH("LEFT")
    picker.barText = barText
    local note = picker:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    note:SetPoint("TOPLEFT", barText, "BOTTOMLEFT", 0, -8)
    note:SetPoint("RIGHT", picker, "RIGHT", -BIND_PAD, 0)
    note:SetJustifyH("LEFT")
    note:SetTextColor(1, 0.45, 0.4)
    picker.note = note

    -- Reads the controller's buttons while the picker is open: keys it handles are kept from the
    -- game (propagation off for that press), every other key reaches the game as normal
    local catcher = CreateFrame("Frame", nil, UIParent)
    catcher:SetFrameStrata("TOOLTIP")
    catcher:SetFrameLevel(9000)
    catcher:SetSize(1, 1)
    catcher:SetPoint("TOPLEFT")
    catcher:Hide()
    picker.catcher = catcher
    catcher:SetScript("OnGamePadButtonDown", function(_, key)
        local handled = picker:IsShown() and picker.modal[key] == true
        SetPropagate(catcher, not handled)
        if not handled then
            return
        end
        picker.down[key] = true
        if key == TRIGGER_LEFT or key == TRIGGER_RIGHT then
            picker.held[key] = true
            UpdateBindPicker(picker)
        else
            BindPress(picker, key)
        end
    end)
    catcher:SetScript("OnGamePadButtonUp", function(_, key)
        local handled = picker.down[key] == true
        picker.down[key] = nil
        if picker.held[key] then
            picker.held[key] = nil
            if picker:IsShown() then
                UpdateBindPicker(picker)
            end
        end
        SetPropagate(catcher, not handled)
        -- Closed, and every key it took is let go: the catcher stops listening
        if not picker:IsShown() and next(picker.down) == nil then
            catcher:Hide()
        end
    end)

    picker:SetScript("OnShow", function(self)
        if GameTooltip then
            GameTooltip:Hide()
        end
        wipe(self.down)
        wipe(self.held)
        catcher:Show()
        if not InCombat() then
            catcher:EnableGamePadButton(true)
        end
        SetPropagate(catcher, true)
    end)
    picker:SetScript("OnHide", function(self)
        wipe(self.held)
        -- The release of the key that closed it still has to be kept from the game
        if next(self.down) == nil or InCombat() then
            catcher:Hide()
        end
        if not InCombat() then
            SetPropagate(catcher, true)
        end
        local anchor = self.anchor
        self.anchor = nil
        if anchor then
            After(0, function()
                if not InCombat() and anchor:IsVisible() then
                    Select(anchor)
                end
            end)
        end
    end)
    catcher:SetScript("OnHide", function()
        wipe(picker.down)
        if not InCombat() then
            catcher:EnableGamePadButton(false)
        end
    end)
    -- Propagation can't be changed in combat: the picker closes when combat starts
    catcher:RegisterEvent("PLAYER_REGEN_DISABLED")
    catcher:SetScript("OnEvent", function()
        picker:Hide()
        catcher:Hide()
    end)
    picker.down = {}
    return picker
end

OpenBindPicker = function(button, itemID)
    if InCombat() or not itemID or not GP.CanBindItems() then
        return
    end
    bindPicker = bindPicker or CreateBindPicker()
    local picker = bindPicker
    picker:Hide()
    picker.itemID = itemID
    wipe(picker.keys)
    picker.modal = {}
    for _, key in ipairs(BIND_MODAL_KEYS) do
        picker.modal[key] = true
    end
    for index = 1, BIND_ACTION_BUTTONS do
        local key = GetBindingKey("GAMEPADACTIONBUTTON" .. index, 1)
        if key then
            picker.keys[key] = index
            picker.modal[key] = true
        end
    end
    local name, _, quality = C_Item.GetItemInfo(itemID)
    local r, g, b = 1, 1, 1
    if quality and C_Item.GetItemQualityColor then
        r, g, b = C_Item.GetItemQualityColor(quality)
    end
    picker.icon:SetTexture(C_Item.GetItemIconByID(itemID))
    picker.name:SetText(name or "")
    picker.name:SetTextColor(r, g, b)
    picker.text:SetText("Press the button to put it on. Hold " .. KeyName(TRIGGER_LEFT) .. ", "
        .. KeyName(TRIGGER_RIGHT) .. " or both for the other bars. " .. KeyName(FACE_RIGHT)
        .. " with no trigger held cancels.")
    picker.note:SetText("")
    picker:ClearAllPoints()
    local x = button:GetCenter()
    if x and UIParent:GetWidth() and x > UIParent:GetWidth() / 2 then
        picker:SetPoint("TOPRIGHT", button, "TOPLEFT", -4, 0)
    else
        picker:SetPoint("TOPLEFT", button, "TOPRIGHT", 4, 0)
    end
    picker.anchor = button
    UpdateBindPicker(picker)
    picker:Show()
end

-- The menu is Sorted's own small popup, shown to the focus manager as Sorted's other popups are,
-- so the cursor goes into it. (The game's context menus take the cursor only when the game
-- itself opens them: opened by an addon, their gamepad setup is refused as insecure.)
local itemMenu
local MENU_WIDTH, ENTRY_HEIGHT, PADDING = 180, 22, 8

local function CreateItemMenu()
    local ok, menu = pcall(CreateFrame, "Frame", "SortedGamepadItemMenu", UIParent, "TooltipBackdropTemplate")
    if not ok or not menu then
        menu = CreateFrame("Frame", "SortedGamepadItemMenu", UIParent)
        local background = menu:CreateTexture(nil, "BACKGROUND")
        background:SetAllPoints()
        background:SetColorTexture(0, 0, 0, 0.9)
    end
    menu:SetFrameStrata("FULLSCREEN_DIALOG")
    menu:SetToplevel(true)
    menu:SetClampedToScreen(true)
    menu:EnableMouse(true)
    menu:Hide()
    menu.entries = {}
    menu:SetScript("OnShow", function()
        if GameTooltip then
            GameTooltip:Hide()
        end
    end)
    menu:SetScript("OnHide", function(self)
        local anchor = self.anchor
        -- The item becomes the bag window's cursor target again (selected now, or when a window
        -- the action opened closes)
        if anchor then
            After(0, function()
                if not InCombat() and anchor:IsVisible() and not (itemMenu and itemMenu:IsShown())
                    and not (splitWindow and splitWindow:IsShown())
                    and not (bindPicker and bindPicker:IsShown()) then
                    Select(anchor)
                end
            end)
        end
    end)
    GP.Track(menu, true, function(self)
        self:Hide()
        return true
    end)
    return menu
end

local function MenuEntry(menu, index)
    local entry = menu.entries[index]
    if entry then
        return entry
    end
    entry = CreateFrame("Button", "SortedGamepadItemMenuEntry" .. index, menu)
    entry:SetSize(MENU_WIDTH - 2 * PADDING, ENTRY_HEIGHT)
    entry:SetPoint("TOPLEFT", menu, "TOPLEFT", PADDING, -PADDING - (index - 1) * ENTRY_HEIGHT)
    entry:RegisterForClicks("LeftButtonUp")
    local text = entry:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    text:SetPoint("LEFT", 6, 0)
    text:SetPoint("RIGHT", -6, 0)
    text:SetJustifyH("LEFT")
    entry.text = text
    entry:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    entry:SetScript("OnClick", function(self)
        local action = self.action
        -- Close first, so a window the action opens (confirmation, split) gets the cursor
        menu:Hide()
        if action then
            action.func()
        end
    end)
    menu.entries[index] = entry
    return entry
end

-- The column headings' menu (grouping, columns), as a right-click opens it; it opens where the
-- mouse pointer is, so it is moved under the heading
function GP.OpenHeadingMenu(button)
    button:Click("RightButton")
    local menu = S.dropdownMenu
    if menu and menu:IsShown() then
        menu:ClearAllPoints()
        menu:SetPoint("TOPLEFT", button, "BOTTOMLEFT", 0, -2)
        if menu.SetClampedToScreen then
            menu:SetClampedToScreen(true)
        end
    end
end

function GP.OpenItemMenu()
    if InCombat() then
        return
    end
    local button = UseTarget()
    if not button then
        return
    end
    if GP.IsColumnHeading(button) then
        GP.OpenHeadingMenu(button)
        return
    end
    GP.ShowActionsMenu(button, GP.ItemActions(button))
end

-- Shows the menu with these actions next to the button (also the item menu's submenus)
function GP.ShowActionsMenu(button, actions)
    if InCombat() or not button or #actions == 0 then
        return
    end
    GP.menuButton = button
    itemMenu = itemMenu or CreateItemMenu()
    local menu = itemMenu
    if menu:IsShown() then
        menu:Hide()
    end
    for index, action in ipairs(actions) do
        local entry = MenuEntry(menu, index)
        entry.action = action
        entry.text:SetText(action.label)
        if action.isDestructive then
            entry.text:SetTextColor(1, 0.25, 0.25)
        else
            entry.text:SetTextColor(1, 1, 1)
        end
        entry:Show()
    end
    for index = #actions + 1, #menu.entries do
        menu.entries[index]:Hide()
        menu.entries[index].action = nil
    end
    menu:SetSize(MENU_WIDTH, #actions * ENTRY_HEIGHT + 2 * PADDING)
    menu:ClearAllPoints()
    local x = button:GetCenter()
    if x and UIParent:GetWidth() and x > UIParent:GetWidth() / 2 then
        menu:SetPoint("TOPRIGHT", button, "TOPLEFT", -4, 0)
    else
        menu:SetPoint("TOPLEFT", button, "TOPRIGHT", 4, 0)
    end
    menu.anchor = button
    menu:Show()
    -- Shown, the menu is listed with the focus manager; the cursor starts on its first entry
    After(0, function()
        if menu:IsShown() then
            Select(menu.entries[1])
        end
    end)
end

moreActionsButton = CreateFrame("Button", MORE_BUTTON, UIParent)
moreActionsButton:SetSize(1, 1)
moreActionsButton:SetPoint("TOPLEFT", UIParent, "BOTTOMRIGHT", 10, -10) -- off screen
moreActionsButton:EnableMouse(false)
moreActionsButton:RegisterForClicks("AnyUp")
moreActionsButton:SetScript("OnClick", function()
    GP.OpenItemMenu()
end)


--------------------------------------------------------------------------------------------------
-- Preparing the lists' buttons for the cursor (out of combat, once per button)
--------------------------------------------------------------------------------------------------

local prepared = setmetatable({}, { __mode = "k" })

local function OnSmartNavSelect(button)
    lastRowButton = button
    ScheduleUseBinding()
    After(0, function()
        EnsureVisible(button)
    end)
end

local function OnSmartNavDeselect()
    ScheduleUseBinding()
end

local function PrepareButton(button)
    if prepared[button] then
        return
    end
    if button.OnSmartNavSelect == nil then
        button.OnSmartNavSelect = OnSmartNavSelect
    end
    if button.OnSmartNavDeselect == nil then
        button.OnSmartNavDeselect = OnSmartNavDeselect
    end
    local register = _G.SmartNavigation_RegisterOutgoingDirNavCallback
    local directions = _G.SMART_NAV_INPUT_DIRECTION
    if register and directions then
        local okDown = pcall(register, button, directions.DOWN, function() OnLeftRow(button, 1) end)
        local okUp = pcall(register, button, directions.UP, function() OnLeftRow(button, -1) end)
        if not (okDown and okUp) then
            return -- tried again next time
        end
    end
    prepared[button] = true
end

local function PrepareFrameButtons(frame, depth)
    if frame:IsObjectType("Button") then
        PrepareButton(frame)
    end
    if depth < 4 then
        for _, child in ipairs({ frame:GetChildren() }) do
            PrepareFrameButtons(child, depth + 1)
        end
    end
end

local ignored = setmetatable({}, { __mode = "k" })
local function Ignore(frame)
    local mark = _G.SmartNavigation_MarkFrameIgnored
    if frame and not ignored[frame] and mark and not InCombat() and pcall(mark, frame) then
        ignored[frame] = true
    end
end

local function PrepareList(list)
    if InCombat() then
        return
    end
    -- Scrolling follows the cursor, so the scroll bar is no stop for it. (Its arrows are also
    -- enabled and disabled by Sorted as the list changes, which must not happen under the cursor.)
    Ignore(list.scrollBar)
    -- The thin resize handles of the column headings are for the mouse. The headings themselves
    -- bind Y (their menu) while the cursor is on them.
    for _, heading in pairs(list.columnHeadings or {}) do
        if heading.resizeButton then
            Ignore(heading.resizeButton)
        end
        if heading.OnSmartNavSelect == nil then
            heading.OnSmartNavSelect = OnSmartNavDeselect
        end
        if heading.OnSmartNavDeselect == nil then
            heading.OnSmartNavDeselect = OnSmartNavDeselect
        end
    end
    for _, rows in ipairs({ list.entryButtons, list.headingButtons }) do
        for _, row in ipairs(rows) do
            PrepareFrameButtons(row, 0)
        end
    end
    HookList(list)
    UpdateEdges(list)
end

local function PreparePanel(panel)
    for _, list in ipairs(S.allLists) do
        if PanelOf(list) == panel then
            PrepareList(list)
        end
    end
end


--------------------------------------------------------------------------------------------------
-- The focus manager
--------------------------------------------------------------------------------------------------

local registered = {} -- frame -> true while the focus manager lists it
local legend -- the button legend under the bag window (below)

local function Register(frame)
    if registered[frame] or InCombat() or not frame:IsShown() or not GP.IsEnabled() then
        return
    end
    local manager = Manager()
    if not (manager and manager.FrameShown) then
        return
    end
    PreparePanel(frame)
    if frame == S.primaryFrame then
        Ignore(legend)
        -- Sorted replaces Blizzard's bag, which it keeps under a hidden frame: it must not be
        -- a window the controller can switch to
        local blizzardBag = _G.ContainerFrameCombinedBags
        if blizzardBag and not blizzardBag:IsVisible() and IsListed(manager, blizzardBag) then
            pcall(manager.FrameHidden, manager, blizzardBag)
        end
    end
    local ok
    if tracked[frame] then
        ok = pcall(manager.HandlePopupShown, manager, frame)
    else
        ok = pcall(manager.FrameShown, manager, frame)
    end
    local listed = IsListed(manager, frame)
    if listed or (listed == nil and ok) then
        registered[frame] = true
    end
end

local function Unregister(frame)
    if frame.sortedFocusGlow then
        frame.sortedFocusGlow:Hide()
    end
    if not registered[frame] or InCombat() then
        return
    end
    local manager = Manager()
    if not manager then
        registered[frame] = nil
        return
    end
    local ok
    if tracked[frame] then
        ok = pcall(manager.HandlePopupHide, manager, frame)
    else
        ok = pcall(manager.FrameHidden, manager, frame)
    end
    local listed = IsListed(manager, frame)
    if listed == false or (listed == nil and ok) then
        registered[frame] = nil
    end
end

local function CloseHandler(frame)
    frame:Hide()
    return true
end

-- Makes a window of Sorted's reachable with the controller while it is shown
-- The glow around the window that has the controller's focus, as the game's own windows have it.
-- The focus manager calls StartFocus / EndFocus on the focused window (through a taint barrier);
-- colour and opacity follow the game's settings for it.
local GLOW_ATLAS, GLOW_OUTSET, GLOW_LAYERS = "gamepad-uiframemetal-focus", 22, 2
local GLOW_COLORS = { [1] = { 1, 0.9, 0.4 }, [2] = { 0, 0, 0 }, [3] = { 0.3, 0.5, 1 } }

local function ShowGlow(frame, show)
    -- A frame behind the window, reaching well past its edges (the window covers the glow's inner
    -- part), with the glow drawn twice, added together
    local glow = frame.sortedFocusGlow
    if not glow and show then
        glow = CreateFrame("Frame", nil, frame)
        glow:SetPoint("TOPLEFT", frame, "TOPLEFT", -GLOW_OUTSET, GLOW_OUTSET)
        glow:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", GLOW_OUTSET, -GLOW_OUTSET)
        glow:SetFrameLevel(max(0, frame:GetFrameLevel() - 1))
        glow:EnableMouse(false)
        glow.textures = {}
        for i = 1, GLOW_LAYERS do
            local texture = glow:CreateTexture(nil, "BACKGROUND")
            if not pcall(texture.SetAtlas, texture, GLOW_ATLAS) then
                return
            end
            texture:SetAllPoints()
            texture:SetBlendMode("ADD")
            glow.textures[i] = texture
        end
        frame.sortedFocusGlow = glow
    end
    if not glow then
        return
    end
    if show then
        local getCVar = C_CVar and C_CVar.GetCVar or GetCVar
        local color = GLOW_COLORS[tonumber(getCVar and getCVar("GamepadFocusStateColor") or nil)]
        for _, texture in ipairs(glow.textures) do
            if color then
                texture:SetVertexColor(color[1], color[2], color[3])
            else
                texture:SetVertexColor(1, 1, 1)
            end
        end
        glow:SetAlpha(tonumber(getCVar and getCVar("GamepadFocusStateOpacity") or nil) or 1)
    end
    glow:SetShown(show)
end

function GP.Track(frame, isPopup, closeHandler)
    if not frame or tracked[frame] ~= nil then
        return
    end
    tracked[frame] = isPopup and true or false
    frame.SmartNavigationCloseHandler = closeHandler or CloseHandler
    -- Windows glow while they have the controller's focus; pop-out menus (the item menu, the
    -- heading menu, dropdowns, the icon picker) don't: the glow looked bad around them
    if not isPopup and frame.StartFocus == nil and frame.EndFocus == nil then
        frame.StartFocus = function(self) ShowGlow(self, true) end
        frame.EndFocus = function(self) ShowGlow(self, false) end
    end
    frame:HookScript("OnShow", Register)
    frame:HookScript("OnHide", Unregister)
    if frame:IsShown() then
        Register(frame)
    end
end

-- New rows were created in a list (the window grew, or the layout changed)
local refreshQueued = {}
function GP.OnListChanged(list)
    local panel = PanelOf(list)
    if not panel or not registered[panel] or refreshQueued[panel] then
        return
    end
    refreshQueued[panel] = true
    After(0, function()
        refreshQueued[panel] = nil
        if InCombat() or not registered[panel] then
            return
        end
        PreparePanel(panel)
        local nav = Nav()
        if nav and nav.RefreshButtonGroups then
            pcall(nav.RefreshButtonGroups, nav, panel)
        end
    end)
end


--------------------------------------------------------------------------------------------------
-- The bag window
--------------------------------------------------------------------------------------------------

local f = S.primaryFrame

-- B: put back a held item, leave the search box, else close the bags
local function PrimaryCloseHandler()
    if GetCursorInfo() then
        ClearCursor()
        return true
    end
    if f.searchBox and f.searchBox:HasFocus() then
        f.searchBox:ClearFocus()
        return true
    end
    S.CloseBag()
    if f:IsShown() then
        f:Hide()
    end
    return true
end

-- Called by the focus manager (through a taint barrier) as the window gains and loses focus
function f:FocusGamepad()
    ScheduleUseBinding()
    After(0, GP.EnableStickScroll)
end
function f:UnfocusGamepad()
    ScheduleUseBinding()
end

-- On opening, the cursor starts on the first item
local function SelectFirstItem()
    if InCombat() or not registered[f] or not f:IsShown() then
        return
    end
    local list = S.primaryItemList
    if not list then
        return
    end
    for _, row in ipairs(list.entryButtons) do
        if row:IsVisible() and row.button and row.button:IsVisible() then
            Select(row.button)
            return
        end
    end
end

-- LB / RB step through the window's parts, left to right:
--   side tabs (bank, guild bank, warband, currency) - column headings - items - category buttons
--   - Sell Trash button (in the footer) - bag buttons (in the footer; the cursor on one highlights
--   the items in that bag)
-- LB goes one part left, RB one part right, and at either end it wraps around (RB on the bags
-- goes to the side tabs, LB on the side tabs to the bags). (From anywhere else, RB goes to the
-- categories and LB to the items.)

local function TrashButton()
    local button = f.foot and f.foot.sellTrashButton
    if button and button:IsVisible() then
        return button
    end
end

-- The part of the window the button is in
local function ZoneOf(button)
    if not button then
        return nil
    end
    if f.foot and button == f.foot.sellTrashButton then
        return "trash"
    end
    if GP.IsColumnHeading(button) then
        return "headings"
    end
    for _, bag in ipairs(S.primaryItemList and S.primaryItemList.containerButtons or {}) do
        if bag == button then
            return "bags"
        end
    end
    for _, tab in ipairs(f.sideTabs or {}) do
        if tab == button then
            return "tabs"
        end
    end
    local _, list = RowOf(button)
    if list and list == S.primaryItemList then
        return "items"
    end
    local categories = f.categoriesFrame
    local parent = button
    for _ = 1, 4 do
        parent = parent and parent:GetParent()
        if parent == categories then
            return "categories"
        end
    end
    return nil
end

-- To the selected category's button, else the first one shown. Returns whether it found one.
local function SelectCategories()
    local categories = f.categoriesFrame
    if not (categories and categories:IsVisible()) then
        return false
    end
    local first
    for _, button in ipairs(categories.buttons or {}) do
        if button:IsVisible() then
            if button.GetChecked and button:GetChecked() then
                Select(button)
                return true
            end
            first = first or button
        end
    end
    if not first and categories.dropdownButton and categories.dropdownButton:IsVisible() then
        first = categories.dropdownButton
    end
    if first then
        Select(first)
        return true
    end
    return false
end

-- To the Sell Trash button in the footer. Returns whether it found it.
local function SelectTrash()
    local button = TrashButton()
    if button then
        Select(button)
        return true
    end
    return false
end

-- To the leftmost bag button shown in the footer. Returns whether it found one.
local function SelectBags()
    local best, bestX
    for _, bag in ipairs(S.primaryItemList and S.primaryItemList.containerButtons or {}) do
        local x = bag:IsVisible() and bag:GetCenter()
        if x and (not bestX or x < bestX) then
            best, bestX = bag, x
        end
    end
    if best then
        Select(best)
        return true
    end
    return false
end

-- Back to the item the cursor was last on in the list, else the first item
local function SelectItems()
    local button = lastRowButton
    local _, list = RowOf(button)
    if button and list and list == S.primaryItemList and button:IsVisible() then
        Select(button)
    else
        SelectFirstItem()
    end
end

-- To the Name heading (sort by name or rarity), else the leftmost column heading shown
local function SelectHeadings()
    local list = S.primaryItemList
    local name = list and list.columnHeadings and list.columnHeadings.NAME
    if name and name:IsVisible() then
        Select(name)
        return
    end
    local best, bestX
    for _, heading in pairs(list and list.columnHeadings or {}) do
        local x = heading:IsVisible() and heading:GetCenter()
        if x and (not bestX or x < bestX) then
            best, bestX = heading, x
        end
    end
    if best then
        Select(best)
    end
end

-- To the open side tab, else the top one shown
local function SelectTabs()
    local best, bestY
    for _, tab in ipairs(f.sideTabs or {}) do
        if tab:IsVisible() then
            if tab.key ~= nil and tab.key == f.selectedSideTab then
                Select(tab)
                return
            end
            local _, y = tab:GetCenter()
            if y and (not bestY or y > bestY) then
                best, bestY = tab, y
            end
        end
    end
    if best then
        Select(best)
    end
end

-- RB
function GP.SelectCategories()
    if InCombat() or not ShoulderWanted() then
        return
    end
    local zone = ZoneOf(GP.CurrentButton())
    if zone == "tabs" then
        SelectHeadings()
    elseif zone == "headings" then
        SelectItems()
    elseif zone == "categories" then
        if not SelectTrash() and not SelectBags() then
            SelectTabs()
        end
    elseif zone == "trash" then
        if not SelectBags() then
            SelectTabs() -- around to the start
        end
    elseif zone == "bags" then
        SelectTabs() -- around to the start
    else
        -- No category buttons shown: on to the Sell Trash button, else the bags
        if not SelectCategories() and not SelectTrash() then
            SelectBags()
        end
    end
end

-- LB
function GP.SelectItems()
    if InCombat() or not ShoulderWanted() then
        return
    end
    local zone = ZoneOf(GP.CurrentButton())
    if zone == "items" then
        SelectHeadings()
    elseif zone == "headings" then
        SelectTabs()
    elseif zone == "tabs" then
        if not SelectBags() and not SelectTrash() then -- around to the end
            SelectItems()
        end
    elseif zone == "bags" then
        if not SelectTrash() and not SelectCategories() then
            SelectItems()
        end
    elseif zone == "trash" then
        if not SelectCategories() then
            SelectItems()
        end
    elseif zone == "categories" or zone == nil then
        SelectItems()
    end
end

-- A on a bag button shows only the items in that bag; A on it again shows all bags again. The
-- chosen bag's button stays lit. (The mouse keeps the game's clicks: pick up, right-click empty.)
local wrappedBags = setmetatable({}, { __mode = "k" })
local function MarkBags(list)
    for _, bag in ipairs(list.containerButtons or {}) do
        if list.filterBag ~= nil and bag.containerID == list.filterBag then
            bag:LockHighlight()
        else
            bag:UnlockHighlight()
        end
    end
end
function GP.ToggleBagFilter(list, bag)
    if list.filterBag == bag then
        list.filterBag = nil
    else
        list.filterBag = bag
    end
    MarkBags(list)
    list:ScheduleUpdate(false, true)
    if list.ScrollToTop then
        list:ScrollToTop()
    end
end
-- The item on the cursor goes into the first free slot of the bags (the old bag after a swap)
function GP.DropCursorItemInBags()
    if not CursorHasItem() or InCombat() then
        return
    end
    for bag = 0, NUM_BAG_SLOTS or 4 do
        local slots = C_Container.GetContainerNumSlots(bag) or 0
        for slot = 1, slots do
            if not C_Container.GetContainerItemInfo(bag, slot) then
                C_Container.PickupContainerItem(bag, slot)
                if not CursorHasItem() then
                    return
                end
            end
        end
    end
end

local function WrapBags(list)
    for _, bag in ipairs(list.containerButtons or {}) do
        if not wrappedBags[bag] then
            wrappedBags[bag] = true
            local original = bag:GetScript("OnClick")
            bag:SetScript("OnClick", function(self, button, down)
                -- With an item on the cursor (a new bag picked up), A puts it in this bag slot
                if button == "LeftButton" and GP.IsCursorOn(self) and not CursorHasItem() then
                    GP.ToggleBagFilter(list, self.containerID)
                elseif original then
                    local placing = button == "LeftButton" and GP.IsCursorOn(self) and CursorHasItem()
                    original(self, button, down)
                    if placing then
                        -- The new bag went in; the old one is on the cursor now: into a free slot
                        After(0.2, GP.DropCursorItemInBags)
                    end
                end
            end)
        end
    end
end

-- D-pad left / right go from bag to bag (the cursor finds no next bag by itself); at the end
-- bag the cursor stays where it is
local function LinkBags(list)
    local directions = _G.SMART_NAV_INPUT_DIRECTION
    if not directions or InCombat() then
        return
    end
    local shown = {}
    for _, bag in ipairs(list.containerButtons or {}) do
        local x = bag:IsVisible() and bag:GetCenter()
        if x then
            shown[#shown + 1] = { button = bag, x = x }
        end
    end
    table.sort(shown, function(a, b) return a.x < b.x end)
    for i, entry in ipairs(shown) do
        local left, right = shown[i - 1], shown[i + 1]
        SetOverride(entry.button, directions.LEFT, left and left.button or entry.button)
        SetOverride(entry.button, directions.RIGHT, right and right.button or entry.button)
    end
end

-- The cursor on a bag button highlights the items in that bag, as the mouse over it does. (The
-- list keeps the bag the mouse is over in mouseIsOverContainer.) Only Sorted's own fields change.
local cursorBag
local bagWatcher = CreateFrame("Frame", nil, f)
bagWatcher:SetScript("OnUpdate", function()
    local list = S.primaryItemList
    if not list then
        return
    end
    WrapBags(list)
    -- When the bags last had the cursor (the loot window takes it before LOOT_OPENED is seen)
    local manager = Manager()
    if manager and manager.isUIFocused == true and manager.focusedFrame == f then
        GP.bagsFocusedAt = GetTime()
    end
    local current = GP.IsEnabled() and GP.CurrentButton()
    local bag = current and ZoneOf(current) == "bags" and current.containerID or nil
    if bag ~= nil then
        LinkBags(list)
    end
    if bag == cursorBag then
        return
    end
    ScheduleUseBinding() -- X empties the bag under the cursor
    if bag ~= nil then
        list.mouseIsOverContainer = bag
    elseif list.mouseIsOverContainer == cursorBag then
        list.mouseIsOverContainer = nil
    end
    cursorBag = bag
    list:UpdateEntryButtonContainerHighlights()
end)
bagWatcher:SetScript("OnHide", function()
    local list = S.primaryItemList
    if cursorBag ~= nil and list and list.mouseIsOverContainer == cursorBag then
        list.mouseIsOverContainer = nil
    end
    cursorBag = nil
end)

for name, func in pairs({ [CATEGORIES_BUTTON] = function() GP.SelectCategories() end,
                          [ITEMS_BUTTON] = function() GP.SelectItems() end }) do
    local button = CreateFrame("Button", name, UIParent)
    button:SetSize(1, 1)
    button:SetPoint("TOPLEFT", UIParent, "BOTTOMRIGHT", 10, -10) -- off screen
    button:EnableMouse(false)
    button:RegisterForClicks("AnyUp")
    button:SetScript("OnClick", func)
end

-- Right stick: scrolls the item list fast. The game's cursor scrolls a list with the right stick
-- when the window names its scroll frame (SmartNavigation:SetScrollFrameForFrame), but only a
-- real scrolling ScrollFrame, and Sorted's lists draw their rows themselves. So the window names a
-- stand-in: an empty ScrollFrame over the list, used as a joystick. It is kept in the middle of a
-- small scroll range; each frame the cursor scrolls it by the stick's speed, and that movement
-- scrolls the list (STICK_ROWS_PER_SECOND with the stick fully up / down) while the stand-in goes
-- back to the middle.
local STICK_ROWS_PER_SECOND = 20
local STICK_CENTER = 1000 -- stand-in pixels either way of the middle

local function StickSpeed()
    local speed = tonumber(GetCVar and GetCVar("SmartNavigationScrollSpeed") or nil)
    if not speed or speed <= 0 then
        speed = 1000
    end
    return speed
end

local function CenterStickProxy(proxy)
    local height = proxy:GetHeight() or 1
    proxy.child:SetSize(max(1, proxy:GetWidth() or 1), height + 2 * STICK_CENTER)
    if proxy.UpdateScrollChildRect then
        proxy:UpdateScrollChildRect() -- the scroll range follows the child's new size now
    end
    proxy.sizedHeight = height
    proxy.syncing = true
    pcall(proxy.SetVerticalScroll, proxy, STICK_CENTER)
    proxy.syncing = false
end

local function OnStickProxyScroll(proxy, offset, list)
    local delta = offset - STICK_CENTER
    CenterStickProxy(proxy)
    if InCombat() or delta == 0 then
        return
    end
    -- The button the cursor is on: it goes back there when the stick is let go (the game may
    -- move the cursor away from the list as it scrolls the stand-in)
    local current = GP.CurrentButton()
    if current and select(2, RowOf(current)) == list then
        proxy.cursorButton = current
    elseif not proxy.cursorButton and lastRowButton and select(2, RowOf(lastRowButton)) == list then
        proxy.cursorButton = lastRowButton
    end
    proxy.lastScroll = GetTime()
    local bar = list.scrollBar
    local _, maxValue = bar:GetMinMaxValues()
    local rows = delta * STICK_ROWS_PER_SECOND / StickSpeed()
    -- The scroll bar may take whole rows only: the stick's movement adds up until it does
    local pending = proxy.pending or 0
    if (pending > 0) ~= (rows > 0) then
        pending = 0 -- the stick turned the other way
    end
    local limit = math.abs(rows) + 1
    pending = min(max(pending + rows, -limit), limit)
    local current = bar:GetValue() or list.scrollPos or 0
    local desired = current + pending
    local value = min(max(desired, 0), maxValue or 0)
    if value ~= current then
        bar.doSmoothing = false
        bar:SetValue(value)
        bar:Update()
        local moved = (bar:GetValue() or value) - current
        if moved ~= 0 then
            proxy.applied = (proxy.applied or 0) + 1
            ScheduleUseBinding()
        end
        pending = pending - moved
    end
    if value ~= desired then
        pending = 0 -- at the top or the end
    end
    proxy.pending = pending
end

local function CreateStickProxy(list)
    local proxy = CreateFrame("ScrollFrame", nil, list)
    proxy:SetAllPoints(list.listFrame)
    proxy:EnableMouse(false)
    proxy:EnableMouseWheel(false)
    proxy.child = CreateFrame("Frame", nil, proxy)
    proxy.child:SetSize(1, 1)
    proxy:SetScrollChild(proxy.child)
    proxy:SetScript("OnVerticalScroll", function(self, offset)
        if self.syncing then
            return
        end
        self.events = (self.events or 0) + 1
        self.lastOffset = offset
        local ok, err = pcall(OnStickProxyScroll, self, offset, list)
        if not ok then
            self.lastError = err
        end
    end)
    -- The window can be resized: the range is kept around the middle
    proxy:SetScript("OnUpdate", function(self)
        -- The stick was let go: the cursor goes back to its button in the list
        local button = self.cursorButton
        if button and self.lastScroll and GetTime() - self.lastScroll > 0.12 then
            self.cursorButton, self.lastScroll = nil, nil
            if not InCombat() and button:IsVisible() and GP.CurrentButton() ~= button then
                Select(button)
                ScheduleUseBinding()
            end
        end
        if self:GetHeight() ~= self.sizedHeight then
            local ok, err = pcall(CenterStickProxy, self)
            if not ok then
                self.lastError = err
            end
        end
    end)
    list.gamepadStickProxy = proxy
    CenterStickProxy(proxy)
    -- As the stand-in scrolls, the cursor would go to the nearest of the stand-in's buttons (it
    -- has none: the cursor would be lost). It stays where it is instead.
    if _G.SmartNavigation_MarkScrollFrameMaintainPreviousButtonOnScroll then
        pcall(SmartNavigation_MarkScrollFrameMaintainPreviousButtonOnScroll, proxy)
    end
    return proxy
end

-- Names the stand-in to the cursor as the bag window's scroll frame
function GP.EnableStickScroll()
    local list = S.primaryItemList
    local nav = Nav()
    if InCombat() or not (list and nav and nav.SetScrollFrameForFrame) or not registered[S.primaryFrame] then
        return
    end
    local proxy = list.gamepadStickProxy or CreateStickProxy(list)
    pcall(nav.SetScrollFrameForFrame, nav, S.primaryFrame, proxy)
end

-- The right stick's glyph on the scroll bar's thumb (as Controller Companion shows it): the right
-- stick scrolls the list. Shown only with the gamepad UI and while the list can scroll.
local STICK_GLYPH_SIZE = 40
local function StickGlyphAtlas()
    local util = _G.InputIconTextureSetUtility
    if util and util.GetActiveInputIconButtonTextures then
        for _, key in ipairs({ "PADRSTICKAXIS", "PADRSTICK" }) do
            local ok, textures = pcall(util.GetActiveInputIconButtonTextures, key)
            local atlas = ok and type(textures) == "table" and textures[1]
            if atlas and C_Texture.GetAtlasInfo(atlas) then
                return atlas
            end
        end
    end
    for _, atlas in ipairs({ "Gamepad-PS-StickR-UpDown-Normal", "gamepad-ps-stickr-normal",
                             "gamepad-xbox1-stickr-normal", "gamepad-generic-stickr-normal" }) do
        if C_Texture.GetAtlasInfo(atlas) then
            return atlas
        end
    end
end
local function CreateStickGlyph(list)
    local bar = list and list.scrollBar
    local thumb = bar and bar.ThumbTexture
    if not thumb or list.gamepadStickGlyph then
        return
    end
    local holder = CreateFrame("Frame", nil, bar)
    holder:SetSize(1, 1)
    holder:SetPoint("CENTER", thumb, "CENTER")
    holder:SetFrameLevel(bar:GetFrameLevel() + 5)
    local glyph = holder:CreateTexture(nil, "OVERLAY")
    glyph:SetSize(STICK_GLYPH_SIZE, STICK_GLYPH_SIZE)
    glyph:SetPoint("CENTER")
    glyph:Hide()
    local elapsedSince = 1
    holder:SetScript("OnUpdate", function(_, elapsed)
        elapsedSince = elapsedSince + elapsed
        if elapsedSince < 0.2 then
            return
        end
        elapsedSince = 0
        local atlas = GP.IsEnabled() and thumb:IsShown() and StickGlyphAtlas()
        if atlas then
            glyph:SetAtlas(atlas)
        end
        glyph:SetShown(atlas and true or false)
    end)
    list.gamepadStickGlyph = glyph
end
f:HookScript("OnShow", function()
    CreateStickGlyph(S.primaryItemList)
end)

-- A legend under the window: A Select · X Use · Y More · B Close · LB Previous section · RB Next section
legend = CreateFrame("Frame", nil, f)
legend:SetSize(1, 24)
legend:SetPoint("TOPLEFT", f, "BOTTOMLEFT", 8, -4)
legend:Hide()
local function CreateLegend()
    if legend.created then
        return
    end
    legend.created = true
    local prompts = {
        { FACE_BOTTOM, _G.ACTION_LABEL_SELECT or "Select" },
        { FACE_LEFT, _G.CONTEXT_ACTION_LABEL_USE or "Use" },
        { FACE_TOP, _G.CONTEXT_ACTION_LABEL_MORE_ACTIONS or "More" },
        { FACE_RIGHT, _G.FRAME_ACTION_CLOSE or CLOSE or "Close" },
        { SHOULDER_LEFT, "Previous section" },
        { SHOULDER_RIGHT, "Next section" },
        { CLEANUP_KEY, "Combine stacks (hold: Clean up bags)" },
    }
    local previous
    for _, prompt in ipairs(prompts) do
        local ok, icon = pcall(CreateFrame, "Frame", nil, legend, "InputIconTextureFrameTemplate")
        if not ok or not icon or not icon.SetInputKey then
            return
        end
        icon:SetSize(22, 22)
        if previous then
            icon:SetPoint("LEFT", previous, "RIGHT", 12, 0)
        else
            icon:SetPoint("LEFT")
        end
        pcall(icon.SetInputKey, icon, prompt[1])
        if prompt[1] == CLEANUP_KEY then
            GP.cleanupIcon = icon
        end
        local label = legend:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        label:SetPoint("LEFT", icon, "RIGHT", 3, 0)
        label:SetText(prompt[2])
        previous = label
    end
    legend.complete = true
end

f:HookScript("OnShow", function()
    if GP.IsEnabled() then
        CreateLegend()
        legend:SetShown(legend.complete == true)
        After(0.05, SelectFirstItem)
    else
        legend:Hide()
    end
end)
f:HookScript("OnHide", function()
    ScheduleUseBinding()
end)

GP.Track(f, false, PrimaryCloseHandler)

-- Opening a container from the bags (a clam, a lockbox) shows the loot window. The loot window
-- hands control back to the player when it closes, so the bag window, still open, lost the
-- cursor. When the bags had the cursor as the loot window opened, they get it back: the bag
-- window is listed again, which focuses it (both through the manager's taint-safe calls).
local bagsHadCursorAtLoot = false
local lootItemID -- the item the cursor was on as the loot window opened (the clam just opened)

-- The row button of the item list showing an item with this ID (nil if none is shown)
local function ShownRowOf(list, itemID)
    for _, row in ipairs(list.entryButtons) do
        local button = row.button
        if row:IsVisible() and button and button:IsVisible() and row.bag and row.slot
            and C_Container.GetContainerItemID(row.bag, row.slot) == itemID then
            return button
        end
    end
end

-- The cursor goes back to the stack of the item opened (the rest of the clams); if none is left,
-- to the item it was on
local function SelectLootedItem(itemID)
    local list = S.primaryItemList
    if not (list and itemID) or InCombat() then
        SelectItems()
        return
    end
    local button = ShownRowOf(list, itemID)
    if button then
        Select(button)
        return
    end
    -- Not in view: scroll to it, then look again
    for i, entry in ipairs(list.displayedEntryData or {}) do
        if entry.bag and entry.slot and C_Container.GetContainerItemID(entry.bag, entry.slot) == itemID then
            ScrollTo(list, floor((i - 1) / SlotsPerRow(list, "entry")))
            After(0.05, function()
                local found = not InCombat() and ShownRowOf(list, itemID)
                if found then
                    Select(found)
                else
                    SelectItems()
                end
            end)
            return
        end
    end
    SelectItems()
end

local lootEvents = CreateFrame("Frame")
lootEvents:RegisterEvent("LOOT_OPENED")
lootEvents:RegisterEvent("LOOT_CLOSED")
lootEvents:SetScript("OnEvent", function(_, event)
    if event == "LOOT_OPENED" then
        -- The loot window may have taken the cursor already: the bags count if they had it a
        -- moment ago
        bagsHadCursorAtLoot = f:IsShown() and GP.bagsFocusedAt ~= nil and GetTime() - GP.bagsFocusedAt < 1.5
        local _, _, info = ItemOf(lastRowButton)
        lootItemID = bagsHadCursorAtLoot and info and info.itemID or nil
        return
    end
    if not bagsHadCursorAtLoot then
        return
    end
    bagsHadCursorAtLoot = false
    After(0.1, function()
        local manager = Manager()
        if InCombat() or not manager or not f:IsShown() or not GP.IsEnabled() then
            return
        end
        local itemID = lootItemID
        lootItemID = nil
        if not (manager.isUIFocused == true and manager.focusedFrame == f) then
            Unregister(f)
            registered[f] = nil -- listed again even if the manager had dropped it already
            Register(f)
        end
        After(0.1, function() SelectLootedItem(itemID) end)
    end)
end)


--------------------------------------------------------------------------------------------------
-- Sorted's other windows and menus
--------------------------------------------------------------------------------------------------

GP.Track(S.settingsFrame, false)
GP.Track(S.settingsProfilesFrame, false) -- shown on first use: a profile must be picked
GP.Track(_G.SortedDropdownMenu, true)
GP.Track(_G.SortedMarkerIconsDropdownFrame, true)
GP.Track(_G.SortedIconPicker, true)


--------------------------------------------------------------------------------------------------
-- The gamepad UI's bags button
--------------------------------------------------------------------------------------------------

-- The radial menu and the shortcut bar call ToggleBackpack_Combined, which hides Blizzard's bag
-- (kept hidden by Sorted) instead of calling CloseBackpack, so Sorted never heard of it. It now
-- toggles Sorted too. (When it opens the bag it goes through OpenBackpack, which Sorted already
-- follows; the second toggle in the same frame is ignored by Sorted's toggle timeout.)
if type(_G.ToggleBackpack_Combined) == "function" then
    hooksecurefunc("ToggleBackpack_Combined", function()
        S.ToggleBag()
    end)
end


--------------------------------------------------------------------------------------------------
-- Combat
--------------------------------------------------------------------------------------------------

local events = CreateFrame("Frame")
events:RegisterEvent("PLAYER_REGEN_DISABLED")
events:RegisterEvent("PLAYER_REGEN_ENABLED")
events:SetScript("OnEvent", function(_, event)
    if event == "PLAYER_REGEN_DISABLED" then
        -- The last moment the game takes these calls: the windows stay open for the mouse, the
        -- controller goes back to the game, and X is the game's again
        for frame in pairs(registered) do
            Unregister(frame)
        end
        if boundButton then
            Bind(nil)
        end
        if shoulderBound then
            BindShoulders(false)
        end
    else
        for frame in pairs(registered) do
            if not frame:IsShown() then
                Unregister(frame)
            end
        end
        for frame in pairs(tracked) do
            if frame:IsShown() then
                Register(frame)
            end
        end
        GP.UpdateUseBinding()
    end
end)


--------------------------------------------------------------------------------------------------
-- /sortedpad: what the controller support sees (for troubleshooting)
--------------------------------------------------------------------------------------------------

SLASH_SORTEDPAD1 = "/sortedpad"
SlashCmdList.SORTEDPAD = function()
    local function Say(...)
        print("|cff80c0ffSorted pad:|r", ...)
    end
    local manager = Manager()
    Say("controller mode", tostring(GP.IsEnabled()), "| in combat", tostring(InCombat() and true or false))
    Say("bags listed", tostring(registered[f] == true), "| focused",
        tostring(manager ~= nil and manager.isUIFocused == true and manager.focusedFrame == f))
    local proxy = S.primaryItemList and S.primaryItemList.gamepadStickProxy
    if proxy then
        Say(("stick scroll: offset %.1f of %.1f, size %.0fx%.0f, child %.0f"):format(
            proxy:GetVerticalScroll() or -1, proxy:GetVerticalScrollRange() or -1,
            proxy:GetWidth() or -1, proxy:GetHeight() or -1, proxy.child:GetHeight() or -1))
        if proxy.lastError then
            Say("stick error:", tostring(proxy.lastError))
        end
        Say("stick events", tostring(proxy.events or 0), "applied", tostring(proxy.applied or 0),
            "last offset", tostring(proxy.lastOffset), "| keeps cursor",
            tostring(proxy.smartNavMaintainPreviousButtonOnScroll), "| bar max",
            tostring(select(2, S.primaryItemList.scrollBar:GetMinMaxValues())), "step",
            tostring(S.primaryItemList.scrollBar.GetValueStep and S.primaryItemList.scrollBar:GetValueStep()), "| speed cvar", tostring(GetCVar and GetCVar("SmartNavigationScrollSpeed")))
        local nav = Nav()
        local active = nav and nav.activeInfo
        Say("cursor scrolls our list", tostring(active ~= nil and active.currentScrollFrame == proxy),
            "| stick scrolling on", tostring(nav and nav.rightStickScrolling),
            "| max speed", tostring(nav and nav.maxScrollSpeed), "| shown", tostring(proxy:IsVisible()))
    else
        Say("stick scroll: not set up")
    end
    local button = GP.CurrentButton()
    if not button then
        Say("cursor: none")
        return
    end
    Say("cursor:", button.GetName and button:GetName() or tostring(button),
        button.isSortedEdge and "(edge target)" or "", "| prepared", tostring(prepared[button] == true))
    local row, list = RowOf(button)
    if not list then
        Say("not in a list")
        return
    end
    local kind, index = SlotOf(list, row)
    local _, maxValue = list.scrollBar:GetMinMaxValues()
    Say("row", tostring(kind), tostring(index), "| last full row", tostring(list.gamepadLastRow),
        "| across", tostring(SlotsPerRow(list, "entry")))
    Say(("scroll %.2f of %.2f"):format(list.scrollPos or -1, maxValue or -1),
        "| can scroll up", tostring(CanScroll(list, -1)), "down", tostring(CanScroll(list, 1)))
    Say("up target", tostring(button["smartNavigationOverride-up"] ~= nil),
        "| down target", tostring(button["smartNavigationOverride-down"] ~= nil))
end
