-- DRWOW Android Mobile Direct Spellbook Driver
-- Replaces DragonUI/modules/spellbook/book_secure.lua in mobile builds.
-- Eliminates RestrictedExecution / SecureHandler template calls so all spell pages,
-- tabs, pagination, casting, and drag-to-actionbar (PickupSpell) work cleanly on DRWOW.

local addon = select(2, ...)
local Book = addon.SpellbookModule

local ipairs, pairs, next = ipairs, pairs, next

Book.SNIPPET = {
    keys = "",
    micro = "",
    vehicle = "",
}

local published = {}
local slots = {}
local backBtn, forwardBtn
local turners = {}

local function getCat(root)
    return root:GetAttribute("cat") or Book.CLASS
end

local function applyLayout(loud)
    local root = Book.root
    if not root then return end
    local cat = getCat(root)
    local pages = root:GetAttribute("pages-" .. cat) or 1
    if pages < 1 then pages = 1 end
    local page = root:GetAttribute("page-" .. cat) or 1
    if page > pages then page = pages end
    if page < 1 then page = 1 end
    root:SetAttribute("page-" .. cat, page)

    for slot = 1, Book.SLOTS do
        local seat = slots[slot]
        if seat then
            local key = cat .. "-" .. page .. "-" .. slot
            local x = root:GetAttribute("x-" .. key)
            local y = root:GetAttribute("y-" .. key)
            if x and y then
                seat:ClearAllPoints()
                seat:SetPoint("TOPLEFT", root, "TOPLEFT", x, y)
                seat:Show()
            else
                seat:Hide()
            end
        end
    end

    if backBtn then
        if page > 1 then backBtn:Enable() else backBtn:Disable() end
    end
    if forwardBtn then
        if page < pages then forwardBtn:Enable() else forwardBtn:Disable() end
    end

    if loud then
        if Book.SyncLoud then Book.SyncLoud() end
    else
        if Book.SyncQuiet then Book.SyncQuiet() end
    end
end

-- Publishing the models ---------------------------------------------------------------------------

function Book.Publish(cat)
    local root = Book.root
    if not root then return end
    local shiftX, shiftY = Book.StageShift("TOPLEFT", Book.contentScale)
    local wanted = {}
    local model = Book.models[cat]
    if model then
        wanted["has-" .. cat] = true
        wanted["pages-" .. cat] = #model.spreads
        for page = 1, #model.spreads do
            local cells = model.spreads[page].cards
            for slot = 1, #cells do
                local cell = cells[slot]
                if cell.entry.cast then
                    local key = cat .. "-" .. page .. "-" .. slot
                    wanted["c-" .. key] = cell.entry.cast
                    wanted["a-" .. key] = cell.entry.autocast
                    wanted["i-" .. key] = cell.entry.index
                    wanted["b-" .. key] = cell.entry.book
                    wanted["x-" .. key] = cell.x + shiftX
                    wanted["y-" .. key] = cell.y - Book.GRID.iconDrop + shiftY
                end
            end
        end
    end
    local previous = published[cat] or {}
    for name in pairs(previous) do
        if wanted[name] == nil then root:SetAttribute(name, nil) end
    end
    for name, value in pairs(wanted) do
        if previous[name] ~= value then root:SetAttribute(name, value) end
    end
    published[cat] = wanted
end

function Book.PublishPresence()
    if not Book.root then return end
    for cat = 1, Book.CATEGORIES do
        local shown = published[cat] or {}
        local exists = Book.CategoryExists(cat) or nil
        if shown["has-" .. cat] ~= exists then
            Book.root:SetAttribute("has-" .. cat, exists)
            shown["has-" .. cat] = exists
            published[cat] = shown
        end
    end
end

function Book.ApplySecure()
    applyLayout(false)
end

function Book.OpenBook(pet)
    if not Book.root then return end
    local root = Book.root
    local cat = root:GetAttribute("cat-book") or Book.CLASS
    if pet and (root:GetAttribute("has-" .. Book.PET) or (Book.CategoryExists and Book.CategoryExists(Book.PET))) then
        cat = Book.PET
    end
    root:SetAttribute("cat", cat)
    if root:IsShown() then
        if next(Book.dirty) and not Book.Locked() then
            Book.Rebuild()
        else
            applyLayout(false)
        end
    else
        root:Show()
        applyLayout(false)
    end
end

function Book.CloseBook()
    if Book.IsOpen() then
        Book.root:Hide()
    end
end

function Book.ToggleBook(wantPet)
    if not Book.root then return end
    local root = Book.root
    local cat = getCat(root)
    if wantPet then
        if not root:GetAttribute("has-" .. Book.PET) then return end
        if root:IsShown() and cat == Book.PET then
            root:Hide()
            return
        end
        Book.OpenBook(true)
    else
        if root:IsShown() and cat ~= Book.PET then
            root:Hide()
            return
        end
        Book.OpenBook(false)
    end
end

-- Controls ----------------------------------------------------------------------------------------

function Book.ArmCaster(button)
    button:SetAttribute("modifiers", "CHATLINK:link,PICKUPACTION:pick,SELFCAST:self")
    button:SetAttribute("checkselfcast", true)
    button:SetAttribute("type1", "spell")
    button:SetAttribute("self-type*", "spell")
end

local function slotLookup(slotId)
    local root = Book.root
    if not root then return nil, nil, nil end
    local cat = getCat(root)
    local page = root:GetAttribute("page-" .. cat) or 1
    local key = cat .. "-" .. page .. "-" .. slotId
    return root:GetAttribute("i-" .. key), root:GetAttribute("b-" .. key), cat
end

local function buildSlot(root, slot)
    local seat = CreateFrame("Button", nil, root)
    seat:Hide()
    seat:SetID(slot)
    seat:SetSize(Book.GRID.iconButton, Book.GRID.iconButton)
    seat:SetFrameLevel(Book.Level("slot"))
    Book.ScaleWithContent(seat)
    seat:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    seat:RegisterForDrag("LeftButton")

    seat:SetScript("OnEnter", Book.SlotEnter)
    seat:SetScript("OnLeave", Book.SlotLeave)
    seat:SetScript("OnMouseDown", Book.SlotPress)
    seat:SetScript("OnMouseUp", Book.SlotRelease)

    seat:SetScript("OnDragStart", function(self)
        local index, book = slotLookup(self:GetID())
        if index and book and PickupSpell then
            pcall(PickupSpell, index, book)
            if Book.SlotDragged then Book.SlotDragged(self) end
        end
    end)

    seat:SetScript("OnReceiveDrag", function(self)
        local index, book = slotLookup(self:GetID())
        if index and book and PickupSpell then
            pcall(PickupSpell, index, book)
            if Book.SlotDragged then Book.SlotDragged(self) end
        end
    end)

    seat:SetScript("OnClick", function(self, button)
        local index, book, cat = slotLookup(self:GetID())
        if index and book then
            local modified = (IsModifiedClick and (IsModifiedClick("CHATLINK") or IsModifiedClick("PICKUPACTION")))
            if not modified then
                if button == "RightButton" and cat == Book.PET and ToggleSpellAutocast then
                    pcall(ToggleSpellAutocast, index, book)
                elseif CastSpell then
                    pcall(CastSpell, index, book)
                end
            end
        end
        if Book.SlotPostClick then Book.SlotPostClick(self) end
    end)

    slots[slot] = seat
end

local function buildClose(root)
    local close = CreateFrame("Button", "DragonUI_SpellbookFrameCloseButton", root)
    close:SetSize(24, 24)
    close:SetPoint("TOPRIGHT", root, "TOPRIGHT", 1, 0)
    close:SetFrameLevel(Book.Level("buttons"))
    close:RegisterForClicks("AnyUp")
    close:SetNormalTexture("Interface\\Buttons\\UI-Panel-MinimizeButton-Up")
    close:SetPushedTexture("Interface\\Buttons\\UI-Panel-MinimizeButton-Down")
    close:SetDisabledTexture("Interface\\Buttons\\UI-Panel-MinimizeButton-Disabled")
    close:SetHighlightTexture("Interface\\Buttons\\UI-Panel-MinimizeButton-Highlight", "ADD")
    close:SetScript("OnClick", function()
        root:Hide()
    end)
    local CP = addon.CharacterPanel
    if CP and CP.ModernizeCloseButton then CP.ModernizeCloseButton(close, root, 1, 0) end
end

function Book.PlaceArrows()
    local x, y = Book.OnBook("BOTTOMRIGHT", -75, 40, Book.contentScale)
    for _, turner in ipairs(turners) do
        turner:ClearAllPoints()
        turner:SetPoint("BOTTOMRIGHT", Book.root, "BOTTOMRIGHT", x + turner.offset, y)
    end
end

local function buildArrow(root, direction, step, offset)
    local turner = CreateFrame("Button", nil, root)
    turner:SetSize(32, 32)
    turner.offset = offset
    turners[#turners + 1] = turner
    turner:SetFrameLevel(Book.Level("catcher"))
    turner:RegisterForClicks("LeftButtonUp")
    local art = "Interface\\Buttons\\UI-SpellbookIcon-" .. direction .. "Page-"
    turner:SetNormalTexture(art .. "Up")
    turner:SetPushedTexture(art .. "Down")
    turner:SetDisabledTexture(art .. "Disabled")
    turner:SetHighlightTexture("Interface\\Buttons\\UI-Common-MouseHilight", "ADD")
    turner:SetScript("OnEnter", Book.PagerEnter)
    turner:SetScript("OnClick", function()
        local cat = getCat(root)
        local pages = root:GetAttribute("pages-" .. cat) or 1
        local page = (root:GetAttribute("page-" .. cat) or 1) + step
        if page < 1 or page > pages then return end
        root:SetAttribute("page-" .. cat, page)
        applyLayout(true)
    end)
    return turner
end

local function buildTabCatcher(root, cat)
    local catcher = CreateFrame("Button", nil, root)
    catcher:Hide()
    catcher:SetID(cat)
    catcher:SetFrameLevel(Book.Level("catcher"))
    catcher:RegisterForClicks("LeftButtonUp")
    catcher:SetScript("OnEnter", Book.TabEnter)
    catcher:SetScript("OnLeave", Book.TabLeave)
    catcher:SetScript("OnClick", function(self)
        local nextCat = self:GetID()
        if getCat(root) ~= nextCat then
            root:SetAttribute("cat", nextCat)
            if nextCat ~= Book.PET then
                root:SetAttribute("cat-book", nextCat)
            end
            applyLayout(true)
        end
        if Book.TabClicked then Book.TabClicked(self) end
    end)
    return catcher
end

function Book.BuildSecure()
    local root = Book.root
    if not root then return end
    root.SpellbookSync, root.SpellbookQuietSync = Book.SyncLoud, Book.SyncQuiet

    root:SetScript("OnMouseWheel", function(self, delta)
        if self:GetAttribute("wheel-off") then return end
        local cat = getCat(self)
        local pages = self:GetAttribute("pages-" .. cat) or 1
        local page = (self:GetAttribute("page-" .. cat) or 1) + (delta > 0 and -1 or 1)
        if page < 1 or page > pages then return end
        self:SetAttribute("page-" .. cat, page)
        applyLayout(true)
    end)

    for slot = 1, Book.SLOTS do
        buildSlot(root, slot)
    end
    buildClose(root)
    forwardBtn = buildArrow(root, "Next", 1, 0)
    backBtn = buildArrow(root, "Prev", -1, -32 - 8)
    Book.PlaceArrows()
    Book.tabCatchers = {}
    for cat = 1, Book.CATEGORIES do
        Book.tabCatchers[cat] = buildTabCatcher(root, cat)
    end
end
