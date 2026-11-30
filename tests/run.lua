-- VocVendor regression tests. Stub-harness: no WoW client needed.
-- Run from anywhere:  lua tests/run.lua   (repo root also fine)
-- Works on Lua 5.1 (the client's dialect) and 5.2+.
--
-- Convention: each test resets stubs, drives ns.* or the frame's OnEvent
-- handler, and asserts. Any failed assert aborts with the test name.

local testDir = debug.getinfo(1, "S").source:gsub("\\", "/"):match("@?(.*/)") or ""
local compatPath = testDir .. "../Compat.lua"
local mainPath = testDir .. "../main.lua"

local passed = 0
local function check(name, cond)
  if not cond then error("FAIL: " .. name, 2) end
  passed = passed + 1
end

-- Fresh stub world per test.
local function loadAddon(world)
  local g = {}
  for k, v in pairs(_G) do g[k] = v end -- inherit stdlib (string, table...)
  g._G = g
  g.print = function(...) world.printed[#world.printed + 1] = table.concat({...}, " ") end
  g.strtrim = function(s) return (tostring(s or ""):gsub("^%s*(.-)%s*$", "%1")) end
  g.SlashCmdList = {}
  -- Flavor identity: 1 is the mainline project, 18 the camelot one, so
  -- the default world is Retail; set world.forever before loadAddon for
  -- the Forever client. Compat.lua alone reads these.
  g.WOW_PROJECT_MAINLINE = 1
  g.WOW_PROJECT_CAMELOT = 18
  g.WOW_PROJECT_ID = world.forever and 18 or 1
  g.NUM_BAG_SLOTS = 4
  g.Enum = {
    ItemClass = { Consumable = 0, Weapon = 2, Armor = 4,
      Miscellaneous = 15, Profession = 19 },
    ItemWeaponSubclass = { Generic = 14, Fishingpole = 20 },
    ItemConsumableSubclass = { Generic = 0, Potion = 1, Elixir = 2,
      Flasksphials = 3, Scroll = 4, Fooddrink = 5, Itemenhancement = 6,
      Bandage = 7, Other = 8, VantusRune = 9, UtilityCurio = 10,
      CombatCurio = 11, Relic = 12, Draught = 13, Device = 14,
      ItemenhancementTemporary = 15 },
    ItemQuality = { Poor = 0, Common = 1, Uncommon = 2, Rare = 3, Epic = 4, Heirloom = 7 },
    ItemBind = { OnEquip = 2, OnAcquire = 1 },
  }
  g.C_Container = {
    GetContainerNumSlots = function(bag)
      if world.bagSizes and world.bagSizes[bag] then
        return world.bagSizes[bag]
      end
      return #(world.bags[bag] or {})
    end,
    -- world.bagFamilies[bag] is the restricted-bag family (nonzero marks
    -- quivers, ammo pouches, soul bags...); free counts truly empty slots.
    GetContainerNumFreeSlots = function(bag)
      local slots = (world.bagSizes and world.bagSizes[bag])
        or #(world.bags[bag] or {})
      local free = 0
      for slot = 1, slots do
        if world.removed[bag .. ":" .. slot] then
          free = free + 1
        else
          local b = world.bags[bag]
          if not (b and b[slot]) then free = free + 1 end
        end
      end
      return free, world.bagFamilies and world.bagFamilies[bag] or 0
    end,
    GetContainerItemLink = function(bag, slot)
      if world.removed[bag .. ":" .. slot] then return nil end
      local b = world.bags[bag]
      return b and b[slot] or nil
    end,
    UseContainerItem = function(bag, slot)
      -- world.sellErrors["bag:slot"] makes the click fail; world.stuck
      -- leaves the item behind so the post-click check sees it.
      -- world.clickFails["bag:slot"] silently skips the sale that many
      -- times first (a transient refusal), then sells normally.
      -- world.emitVendorError replays a UI_ERROR_MESSAGE mid-sale, the
      -- way the engine answers a refused click.
      if world.emitVendorError and world.frame then
        world.frame.onEvent(nil, "UI_ERROR_MESSAGE", 1, world.emitVendorError)
      end
      if world.sellErrors[bag .. ":" .. slot] then error("sell failed") end
      local fails = world.clickFails[bag .. ":" .. slot]
      if fails and fails > 0 then
        world.clickFails[bag .. ":" .. slot] = fails - 1
        return true
      end
      world.sold[#world.sold + 1] = { bag = bag, slot = slot }
      if not world.stuck[bag .. ":" .. slot] then
        world.removed[bag .. ":" .. slot] = true
      end
      return true
    end,
    -- world.equipSets["bag:slot"] = true marks a slot in a saved set.
    GetContainerItemEquipmentSetInfo = function(bag, slot)
      return world.equipSets[bag .. ":" .. slot] == true, ""
    end,
    -- world.noValues["bag:slot"] = true marks a slot the vendor will not
    -- buy (C_Container.GetContainerItemInfo reports hasNoValue there).
    -- world.noContainerInfo simulates a client without that API.
    GetContainerItemInfo = function(bag, slot)
      if world.noContainerInfo then return nil end
      return { hasNoValue = world.noValues[bag .. ":" .. slot] == true,
        stackCount = world.stackCounts[bag .. ":" .. slot],
        isLocked = world.locked[bag .. ":" .. slot] == true }
    end,
    PickupContainerItem = function(bag, slot)
      world.cursor = { bag = bag, slot = slot }
    end,
  }
  g.C_Item = {
    GetItemInfoInstant = function(link)
      return world.itemIDs[link], nil, nil, world.slots[link], nil,
        world.classIDs[link], world.subclassIDs[link]
    end,
    GetItemInfo = function(link)
      if world.uncached[link] then return nil end
      -- 17th return is Blizzard's own isCraftingReagent flag
      -- (ItemDocumentation, live + forever); world.reagents[link]
      -- marks it in the harness.
      local reagent = world.reagents[link] == true and true or nil
      return link, link, world.rarities[link], world.levels[link],
        world.minLevels[link], nil, nil, world.maxStacks[link], world.slots[link],
        world.textures[link],
        world.prices[link], world.classIDs[link], world.subclassIDs[link],
        world.bindTypes[link], world.expansions[link], world.setIDs[link], reagent, nil
    end,
    GetDetailedItemLevelInfo = function(link) return world.levels[link] end,
    IsItemBindToAccountUntilEquip = function(link) return world.warbound[link] == true end,
    -- world.cosmetic[itemID] marks a cosmetic item; world.transmogSet
    -- [itemID] a transmog-set piece. Both default to ordinary gear.
    -- (Blizzard takes the numeric ID here, like its own callers do.)
    IsCosmeticItem = function(itemID) return world.cosmetic[itemID] == true end,
    GetItemLearnTransmogSet = function(itemID) return world.transmogSet[itemID] end,
    -- world.artifactPower[link] marks an artifact-power token.
    IsArtifactPowerItem = function(item) return world.artifactPower[item] == true end,
  }
  g.C_TransmogCollection = {
    -- world.noTransmog[link] marks an appearance the player lacks.
    PlayerHasTransmogByItemInfo = function(link)
      return world.noTransmog[link] ~= true
    end,
  }
  g.C_ToyBox = {
    -- world.toyInfo[itemID] non-nil marks a toy item.
    GetToyInfo = function(itemID) return world.toyInfo[itemID] end,
  }
  -- world.ownedToys[itemID] marks a toy the player owns.
  g.PlayerHasToy = function(itemID) return world.ownedToys[itemID] == true end
  -- world.completedQuestIDs lists completed quest IDs; world.questTitles
  -- maps them to titles for the dead-quest tooltip match.
  g.C_QuestLog = {
    GetAllCompletedQuestIDs = function() return world.completedQuestIDs end,
    GetTitleForQuestID = function(id) return world.questTitles[id] end,
  }
  g.DeleteCursorItem = function()
    if world.deleteErrors then error("delete failed") end
    if world.cursor then
      world.removed[world.cursor.bag .. ":" .. world.cursor.slot] = true
      world.cursor = nil
      return true
    end
    return false
  end
  g.C_PetJournal = {
    -- world.petSpecies[itemID] = speciesID marks a pet item; the 13th
    -- return is the species, matching Blizzard's signature.
    GetPetInfoByItemID = function(itemID)
      local s = world.petSpecies[itemID]
      if s == nil then return nil end
      return nil, nil, nil, nil, nil, nil, nil, nil, nil, nil, nil, nil, s
    end,
    -- world.petOwned[speciesID] marks a collected pet.
    GetNumCollectedInfo = function(speciesID)
      if world.petOwned[speciesID] then return 1, 1 end
      return 0, 1
    end,
  }
  g.C_AddOns = {
    -- world.loadedAddons[name] = true marks an installed+loaded addon.
    IsAddOnLoaded = function(n) return world.loadedAddons[n] == true end,
  }
  g.C_MerchantFrame = {
    GetNumJunkItems = function() return world.junkCount end,
    SellAllJunkItems = function()
      world.junkSold = true
      world.money = world.money + world.junkValue
    end,
    -- world.merchantAmmo[index] is the full MerchantItemInfo struct plus
    -- .link for a Fill Ammo good; other slots answer with the bare
    -- merchantGoods name, or nothing when empty.
    GetItemInfo = function(index)
      if world.merchantAmmo[index] then return world.merchantAmmo[index] end
      local name = world.merchantGoods[index]
      if name == nil then return {} end
      return { name = name }
    end,
  }
  g.C_SpellBook = {
    ContainsAnyDisenchantSpell = function() return world.canDE == true end,
  }
  g.GetMoney = function() return world.money end
  g.GetInventoryItemLink = function(_, slotID) return world.equipped[slotID] end
  g.CanMerchantRepair = function() return world.canRepair end
  g.GetRepairAllCost = function() return world.repairCost, world.repairCan end
  g.RepairAllItems = function(useGuild)
    world.repairs[#world.repairs + 1] = useGuild and true or false
    if useGuild and not world.guildCovers then
      return -- guild attempt fails: damage remains
    end
    world.repairCan = false
    world.money = world.money - world.repairCost
  end
  g.CanGuildBankRepair = function() return world.guildRepair end
  g.SOUNDKIT = { ITEM_REPAIR = 7994, IG_MAINMENU_OPTION_CHECKBOX_ON = 856 }
  g.PlaySound = function(id) world.playedSounds[#world.playedSounds + 1] = id end
  g.MerchantFrame = {
    IsShown = function() return world.merchantOpen end,
    selectedTab = 1,
    page = 1,
    scripts = {},
    SetScript = function(self, n, fn) self.scripts[n] = fn end,
    HookScript = function(self, n, fn)
      local prev = self.scripts[n]
      self.scripts[n] = function(...)
        if prev then prev(...) end
        return fn(...)
      end
    end,
  }
  -- world.merchantGoods[index] is the displayed name of that merchant
  -- slot; a missing slot is empty (stays bright under any query).
  g.GetMerchantItemInfo = function(index)
    local name = world.merchantGoods[index]
    if name == nil then return nil end
    return name, 136000 + index, 100, 1, -1, true, true
  end
  world.blizzClick = function() world.blizzClicked = true end
  g.MerchantSellAllJunkButton = {
    IsShown = function() return true end,
    GetScript = function(_, n)
      if n == "OnClick" then return world.blizzClick end
    end,
    SetScript = function(_, n, fn) world.hookedClick[n] = fn end,
    SetEnabled = function(_, e) world.buttonEnabled = e end,
  }
  g.hooksecurefunc = function(n, fn, h)
    if type(n) == "table" and type(fn) == "string" then
      world.hooks[n] = world.hooks[n] or {}
      world.hooks[n][fn] = h
    else
      world.hooks[n] = fn
    end
  end
  -- Blizzard's own refresh; the search post-hooks it (nil it to test
  -- the missing-update gate).
  g.MerchantFrame_Update = function() end
  g.UIParent = {}
  g.UISpecialFrames = {}
  g.InCombatLockdown = function() return world.combat == true end
  g.IsMouseButtonDown = function() return false end
  g.C_Spell = {
    GetSpellName = function(spellID) return world.deSpellName end,
    -- world.spellDescs[spellID] is the Use-spell description text the
    -- consumable ranker parses numbers and keywords from.
    GetSpellDescription = function(spellID) return world.spellDescs[spellID] end,
  }
  -- world.itemSpells[link] = { name, spellID } marks a consumable's
  -- Use effect; a link without one has no parseable power.
  g.C_Item.GetItemSpell = function(link)
    local s = world.itemSpells[link]
    if not s then return nil end
    return s[1], s[2]
  end
  g.UnitStat = function(_, i) return (world.unitStats or {})[i] end
  g.UnitLevel = function() return world.playerLevel end
  g.UnitPowerMax = function() return world.playerMana end
  -- Fill Ammo gate (forever): world.usesAmmo / world.ammoNeeded drive the
  -- presence-gated reads; both absent means no ammo user.
  -- world.itemFamilies[link-or-ID] is the C_Item.GetItemFamily answer
  -- (the bag family the item fits into); missing means unknown.
  g.C_Item.GetItemFamily = function(item)
    return (world.itemFamilies or {})[item]
  end
  g.UnitUsesAmmo = function() return world.usesAmmo end
  g.C_PaperDollInfo = {
    AmmoNeeded = function() return world.ammoNeeded end,
    GetInventorySlotInfo = function() return world.ammoSlotID end,
  }
  -- Blizzard's own bag-button base ID (MainMenuBarBagButtons.lua); the
  -- addon derives bag inventory slots from it.
  g.CharacterBag0Slot = { GetID = function() return 20 end }
  -- Fill Ammo merchant reads (forever Mainline MerchantFrame.lua):
  -- world.merchantAmmo[index] = { name, price, stackCount, numAvailable,
  -- isPurchasable, isUsable, hasExtendedCost, link };
  -- world.merchantNum counts the shelf. Purchases land in bag 1, topping
  -- up partials first like the client's autostore.
  g.GetMerchantNumItems = function()
    return world.merchantNum or #(world.merchantGoods or {})
  end
  g.GetMerchantItemLink = function(index)
    local good = world.merchantAmmo[index]
    return good and good.link or nil
  end
  g.GetMerchantItemMaxStack = function(index)
    if world.merchantMaxStack[index] then
      return world.merchantMaxStack[index]
    end
    local good = world.merchantAmmo[index]
    if good and good.link then return world.maxStacks[good.link] end
    return nil
  end
  g.BuyMerchantItem = function(index, qty)
    local good = world.merchantAmmo[index]
    if world.buyFails then error("buy failed") end
    local perStack = (good and good.stackCount) or 200
    qty = qty or perStack
    world.buys[#world.buys + 1] = { index = index, qty = qty }
    local link = good and good.link
    if not link then return end
    if good and good.price then
      world.money = world.money - good.price * qty / perStack
    end
    local maxStack = world.maxStacks[link] or 200
    local order = { 1, 2, 3, 4, 0 } -- quivers first, backpack last
    local remaining = qty
    for _, bag in ipairs(order) do
      if remaining <= 0 then break end
      local size = (world.bagSizes and world.bagSizes[bag])
        or #(world.bags[bag] or {})
      world.bags[bag] = world.bags[bag] or {}
      for slot = 1, size do
        if remaining <= 0 then break end
        local key = bag .. ":" .. slot
        local cur = (not world.removed[key]) and world.bags[bag][slot] or nil
        if cur == link then
          local room = maxStack - (world.stackCounts[key] or 1)
          if room > 0 then
            local add = math.min(room, remaining)
            world.stackCounts[key] = (world.stackCounts[key] or 1) + add
            remaining = remaining - add
          end
        end
      end
    end
    for _, bag in ipairs(order) do
      if remaining <= 0 then break end
      local size = (world.bagSizes and world.bagSizes[bag])
        or #(world.bags[bag] or {})
      for slot = 1, size do
        if remaining <= 0 then break end
        local key = bag .. ":" .. slot
        local cur = (not world.removed[key]) and world.bags[bag][slot] or nil
        if cur == nil then
          local add = math.min(maxStack, remaining)
          world.bags[bag][slot] = link
          world.removed[key] = nil
          world.stackCounts[key] = add
          remaining = remaining - add
        end
      end
    end
  end
  -- Macro globals (verified against Blizzard's own MacroUI on both
  -- branches): world.macros[name] = { index, icon, body, perChar }.
  -- world.noMacros removes them all, testing the presence gate.
  g.GetMacroInfo = function(id)
    for name, m in pairs(world.macros) do
      if m.index == id then return name, m.icon, m.body end
    end
    return nil
  end
  g.GetNumMacros = function()
    local n = 0
    for _ in pairs(world.macros) do n = n + 1 end
    return 0, n
  end
  g.CreateMacro = function(name, icon, body, perChar)
    world.macroSeq = world.macroSeq + 1
    world.macros[name] =
      { index = world.macroSeq, icon = icon, body = body, perChar = perChar }
    return world.macroSeq
  end
  g.EditMacro = function(index, name, icon, body)
    for old, m in pairs(world.macros) do
      if m.index == index then
        world.macros[old] = nil
        world.macros[name] =
          { index = index, icon = icon, body = body, perChar = m.perChar }
        world.macroEdits = world.macroEdits + 1
        return index
      end
    end
    return nil
  end
  if world.noMacros then
    g.GetMacroInfo, g.GetNumMacros = nil, nil
    g.CreateMacro, g.EditMacro = nil, nil
  end
  -- world.withTimer queues deferred visit work instead of running it
  -- now (world.timerFails makes the timer API error, testing the
  -- immediate fallback); fire it with world.deferred in test order.
  if world.withTimer then
    if world.timerFails then
      g.C_Timer = { After = function() error("no timers") end }
    else
      g.C_Timer = { After = function(_, fn)
        world.deferred[#world.deferred + 1] = fn
      end }
    end
  end
  -- world.denySecrets simulates the client refusing a secret read:
  -- the gated code must degrade, never error.
  g.canaccessvalue = function() return world.denySecrets ~= true end
  local function makeFrame(ftype, fname, template)
    local f = { events = {}, scripts = {}, attrs = {}, ctype = ftype,
      cname = fname, ctemplate = template, shown = false }
    f.RegisterEvent = function(_, e) f.events[e] = true end
    f.SetScript = function(_, n, fn) f.scripts[n] = fn end
    f.GetScript = function(_, n) return f.scripts[n] end
    -- Quest-tip frames (GameTooltipTemplate): the dead-quest detector
    -- reads item tooltips through these. world.tipLines[link] is the
    -- list of left-side text lines for that link.
    if type(template) == "string"
      and template:find("GameTooltipTemplate", 1, true) then
      f.SetOwner = function() end
      f.ClearLines = function() end
      f.SetHyperlink = function(_, link) world.tipLink = link end
      f.NumLines = function() return #(world.tipLines[world.tipLink] or {}) end
    end
    f.HookScript = function(_, n, fn)
      local prev = f.scripts[n]
      f.scripts[n] = function(...)
        if prev then prev(...) end
        return fn(...)
      end
    end
    f.SetAttribute = function(_, n, v) f.attrs[n] = v end
    f.GetAttribute = function(_, n) return f.attrs[n] end
    f.RegisterForClicks = function() end
    f.SetText = function(_, t) f.text = t end
    f.GetText = function() return f.text or "" end
    f.SetAutoFocus = function() end
    f.ClearFocus = function() end
    f.SetAlpha = function(_, a) f.alpha = a end
    f.SetSize = function(_, w, h) f.size = { w, h } end
    f.SetPoint = function(_, ...) f.point = { ... } end
    f.ClearAllPoints = function() f.cleared = true end
    f.SetMovable = function() end
    f.EnableMouse = function() end
    f.RegisterForDrag = function() end
    f.StartMoving = function() end
    f.StopMovingOrSizing = function() end
    f.Show = function() f.shown = true end
    f.Hide = function()
      f.shown = false
      if f.scripts.OnHide then f.scripts.OnHide(f) end
    end
    f.IsShown = function() return f.shown end
    f.CreateFontString = function()
      local fs = {}
      fs.SetPoint = function() end
      fs.SetText = function(_, t) fs.text = t end
      fs.SetTextColor = function() end
      fs.Show = function() end
      fs.Hide = function() end
      return fs
    end
    f.CreateTexture = function()
      local tx = {}
      tx.SetSize = function() end
      tx.SetPoint = function() end
      tx.SetAllPoints = function() end
      tx.SetTexture = function(_, t) tx.texture = t end
      tx.Show = function() tx.hidden = false end
      tx.Hide = function() tx.hidden = true end
      return tx
    end
    -- BasicFrameTemplateWithInset ships TitleText and CloseButton.
    if type(template) == "string"
      and template:find("BasicFrameTemplateWithInset", 1, true) then
      f.TitleText = { SetText = function(_, t) f.title = t end }
      f.CloseButton = {
        SetScript = function(_, n, fn)
          f.closeScripts = f.closeScripts or {}
          f.closeScripts[n] = fn
        end,
        SetPoint = function() end,
      }
    end
    return f
  end
  g.CreateFrame = function(ftype, fname, parent, template)
    if ftype == "Button" and type(template) == "string"
      and template:find("SecureActionButtonTemplate", 1, true)
      and world.noSecure then
      return nil -- client without secure buttons: the window stays shut
    end
    local f = makeFrame(ftype, fname, template)
    world.frames[#world.frames + 1] = f
    return f
  end
  g.GameTooltip = {
    SetOwner = function(_, owner, anchor) world.gametip.owner, world.gametip.anchor = owner, anchor end,
    ClearLines = function() world.gametip.lines = {} world.gametip.colors = {} end,
    SetText = function(_, t, r, gg, b) world.gametip.title = t world.gametip.titleColor = { r, gg, b } end,
    AddLine = function(_, t, r, gg, b)
      world.gametip.lines[#world.gametip.lines + 1] = t
      world.gametip.colors[#world.gametip.colors + 1] = { r, gg, b }
    end,
    Show = function() world.gametip.shown = true end,
    Hide = function() world.gametip.shown = false end,
    SetHyperlink = function(_, link) world.gametip.link = link end,
  }
  -- Tooltip text lines for the VocVendorQuestTip frame the dead-quest
  -- detector creates.
  for i = 1, 8 do
    g["VocVendorQuestTipTextLeft" .. i] = {
      GetText = function() return (world.tipLines[world.tipLink] or {})[i] end,
    }
  end
  -- world.withMacroFrame provides the macro window (open when
  -- world.macroFrameOpen): the parked-update hook runs against it.
  if world.withMacroFrame then
    local mf = makeFrame("Frame", "MacroFrame")
    mf.shown = world.macroFrameOpen == true
    g.MacroFrame = mf
    world.macroFrame = mf
  end
  g.StaticPopupDialogs = {}
  g.StaticPopup_Show = function(which, a, b, data)
    world.popups[#world.popups + 1] = { which = which, a = a, b = b, data = data }
  end
  g.StaticPopup_Hide = function(which, data)
    world.hiddenPopups[#world.hiddenPopups + 1] = { which = which, data = data }
  end
  g.Settings = {
    RegisterVerticalLayoutCategory = function(n)
      world.settingsCategory = n
      return { id = 7, GetID = function() return 7 end }
    end,
    RegisterAddOnCategory = function() end,
    RegisterAddOnSetting = function(_, var, key, _, _, label, default)
      world.settingsReg[var] = { key = key, label = label, default = default }
      world.lastRegKey = key
      return { var = var,
        SetValueChangedCallback = function(_, fn) world.settingCallbacks[var] = fn end }
    end,
    -- Initializers carry their setting key so gating tests can name the
    -- parent each child hangs under.
    CreateCheckbox = function()
      world.settingsChecks = world.settingsChecks + 1
      local init = { key = world.lastRegKey }
      init.SetParentInitializer = function(self, parent, pred)
        world.gated[#world.gated + 1] = { child = self, parent = parent, pred = pred }
      end
      return init
    end,
    CreateSliderOptions = function(min, max, step)
      return { min = min, max = max, step = step,
        SetLabelFormatter = function() end }
    end,
    CreateSlider = function()
      world.settingsSliders = world.settingsSliders + 1
      local init = { key = world.lastRegKey }
      init.SetParentInitializer = function(self, parent, pred)
        world.gated[#world.gated + 1] = { child = self, parent = parent, pred = pred }
      end
      return init
    end,
    RegisterInitializer = function(_, init)
      world.settingsHeaders[#world.settingsHeaders + 1] = init
    end,
    OpenToCategory = function() end,
  }
  g.CreateSettingsListSectionHeaderInitializer = function(name)
    return { header = name }
  end
  g.MinimalSliderWithSteppersMixin = { Label = { Right = {} } }
  -- Pawn guest: world.pawnUpgrades[link] = true means Pawn flags an upgrade.
  if world.withPawn then
    g.PawnGetItemData = function(link) return { Link = link } end
    g.PawnIsItemAnUpgrade = function(item)
      if world.pawnUpgrades[item.Link] then return { { UpgradeInfo = 0.1 } } end
      return {}
    end
  end
  -- AutoGear guest: world.gearScores[link] is the tooltip-shown score.
  -- A link without one reads as unknown, never zero.
  if world.withAutoGear then
    g.AutoGearReadItemInfo = function(_, _, _, _, _, link)
      if world.gearScores[link] == nil then return nil end
      return { link = link }
    end
    g.AutoGearDetermineItemScore = function(info)
      return world.gearScores[info.link]
    end
  end
  -- Zygor guest: world.zygorScores[link] is the Gear Advisor score;
  -- world.zygorUpgrades[link] = true means IsUpgrade flags an upgrade.
  -- A link without a score reads as unknown, never zero.
  if world.withZygor then
    g.ZGV = { ItemScore = {
      GetItemScore = function(_, link)
        local s = world.zygorScores[link]
        if s == nil then return -1, false, "no info yet" end
        return s, true, "scored ok"
      end,
      Upgrades = {
        IsUpgrade = function(_, link)
          if world.zygorUpgrades[link] then
            return true, 1, 10, 500, "ok"
          end
          return false, nil, 0, 0, "not upgrade"
        end,
      },
    } }
  end

  -- Both tocs list Compat.lua before main.lua; the harness loads the
  -- same order into one namespace.
  local function loadFile(path)
    local src = assert(io.open(path, "r")):read("*a")
    if setfenv then
      local chunk = assert(loadstring(src, "@" .. path))
      setfenv(chunk, g)
      return chunk
    end
    return assert(load(src, "@" .. path, "t", g))
  end
  local ns = {}
  loadFile(compatPath)("VocVendor", ns)
  loadFile(mainPath)("VocVendor", ns)
  -- Blizzard's own merchant rows, created after the event frame so
  -- world.frames[1] stays the event frame.
  world.merchantButtons = {}
  for i = 1, 10 do
    local row = makeFrame("Frame", "MerchantItem" .. i)
    row.shown = true -- Blizzard never hides the row frame, only its button
    g["MerchantItem" .. i] = row
    world.merchantButtons[i] = row
  end
  world.frame = world.frames[1] -- the event frame, created at load
  world.frame.onEvent = function(...)
    return world.frames[1].scripts.OnEvent(...)
  end
  world.ns = ns
  world.env = g
  return ns
end

local function newWorld()
  return {
    bags = {}, slots = {}, minLevels = {}, levels = {}, classIDs = {},
    subclassIDs = {}, rarities = {}, prices = {}, bindTypes = {},
    setIDs = {}, itemIDs = {}, uncached = {}, warbound = {}, equipSets = {}, expansions = {}, reagents = {},
    equipped = {}, printed = {}, frames = {}, gametip = { lines = {}, colors = {} },
    macros = {}, macroSeq = 0, macroEdits = 0, playerLevel = 60, playerMana = 100,
    textures = {},
    money = 100000, junkCount = 0, junkValue = 0, junkSold = false,
    sold = {}, repairs = {}, popups = {},
    canRepair = true, repairCost = 0, repairCan = false,
    guildRepair = false, guildCovers = true,
    merchantOpen = true, withPawn = false, pawnUpgrades = {}, canDE = false,
    withAutoGear = false, gearScores = {},
    withZygor = false, zygorScores = {}, zygorUpgrades = {},
    settingsReg = {}, settingsChecks = 0, settingsSliders = 0,
    settingCallbacks = {}, settingsHeaders = {}, gated = {},
    lastRegKey = nil,
    settingsCategory = nil, savedVars = nil,
    blizzClicked = false, hookedClick = {}, hooks = {}, buttonEnabled = nil,
    playedSounds = {}, noValues = {},
    removed = {}, stuck = {}, sellErrors = {}, clickFails = {}, locked = {}, deferred = {},
    itemSpells = {}, spellDescs = {}, unitStats = {}, hiddenPopups = {},
    stackCounts = {}, maxStacks = {},
    cosmetic = {}, transmogSet = {}, noTransmog = {},
    toyInfo = {}, ownedToys = {}, petSpecies = {}, petOwned = {},
    artifactPower = {}, completedQuestIDs = {}, questTitles = {},
    tipLines = {}, tipLink = nil, cursor = nil,
    merchantGoods = {},
    merchantAmmo = {}, merchantMaxStack = {}, merchantNum = nil,
    buys = {}, buyFails = false, bagSizes = {}, bagFamilies = {},
    itemFamilies = {},
    usesAmmo = nil, ammoNeeded = nil, ammoSlotID = nil,
    loadedAddons = {},
    combat = false, deSpellName = "Disenchant", noSecure = false,
  }
end

-- Simulate the client deserializing SavedVariables (a FRESH table replaces
-- the file-top default) and then firing ADDON_LOADED.
local function clientLoaded(w)
  w.env.VocVendorDB = w.savedVars or {}
  w.frame.onEvent(nil, "ADDON_LOADED", "VocVendor")
end

-- Gear factory: unique link with the fields isOldGear reads.
local gearSeq = 0
local function gear(w, o)
  gearSeq = gearSeq + 1
  local link = "item:gear" .. gearSeq
  w.itemIDs[link] = 1000 + gearSeq
  w.slots[link] = o.slot or "INVTYPE_HEAD"
  w.classIDs[link] = o.classID or 4 -- armor
  w.subclassIDs[link] = o.sub or 0
  w.rarities[link] = o.rarity or 4
  w.levels[link] = o.level or 100
  w.minLevels[link] = 1
  w.prices[link] = o.price or 1000
  w.bindTypes[link] = o.bindType or 1 -- BoP
  -- Previous expansion by default, so existing sell-expectations hold;
  -- pass expansion = 11 for current-expansion (Midnight) gear.
  w.expansions[link] = o.expansion or 10
  if o.warbound then w.warbound[link] = true end
  if o.reagent then w.reagents[link] = true end
  return link
end

local function putBag(w, link)
  w.bags[0] = w.bags[0] or {}
  w.bags[0][#w.bags[0] + 1] = link
  return 0, #w.bags[0]
end

-- Consumable factory: unique link with the fields the consumable sale
-- reads. sub is an ItemConsumableSubclass ID; desc is the Use-spell
-- description; noSpell leaves the item without one (unranked).
local useSeq = 0
local function use(w, o)
  o = o or {}
  useSeq = useSeq + 1
  local link = "item:use" .. useSeq
  w.itemIDs[link] = 5000 + useSeq
  w.slots[link] = ""
  w.classIDs[link] = o.class or 0 -- Consumable
  w.subclassIDs[link] = o.sub or 5
  w.rarities[link] = o.rarity or 1
  w.levels[link] = o.ilvl or 100
  w.minLevels[link] = o.minLevel or 1
  w.prices[link] = o.price or 100
  w.expansions[link] = o.expansion or 10
  w.maxStacks[link] = o.max or 20
  w.textures[link] = 136000 + useSeq
  if not o.noSpell then
    local sid = 9000 + useSeq
    w.itemSpells[link] = { "UseEffect" .. useSeq, sid }
    w.spellDescs[sid] = o.desc or ""
  end
  return link
end

-- Put a link in bag 0 holding n items.
local function putStack(w, link, n)
  w.bags[0] = w.bags[0] or {}
  w.bags[0][#w.bags[0] + 1] = link
  w.stackCounts["0:" .. #w.bags[0]] = n or 1
  return 0, #w.bags[0]
end

-- Ammo factory: a projectile link with the fields the Fill Ammo scan
-- reads. sub 2 is arrows, sub 3 bullets.
local ammoSeq = 0
local function ammo(w, o)
  o = o or {}
  ammoSeq = ammoSeq + 1
  local link = "item:ammo" .. ammoSeq
  w.itemIDs[link] = 7000 + ammoSeq
  w.classIDs[link] = 6 -- Projectile
  w.subclassIDs[link] = o.sub or 2
  w.minLevels[link] = o.minLevel or 1
  w.levels[link] = o.ilvl or o.minLevel or 1
  w.prices[link] = 0
  w.maxStacks[link] = o.max or 200
  w.rarities[link] = 1
  w.expansions[link] = 0
  return link
end

-- Quiver factory: equips a quiver/ammo pouch in bag slot `bag` with `size`
-- slots and marks its restricted family.
local quiverSeq = 0
local function quiver(w, bag, size, o)
  o = o or {}
  quiverSeq = quiverSeq + 1
  local link = "item:quiver" .. quiverSeq
  w.itemIDs[link] = 8000 + quiverSeq
  w.classIDs[link] = 11 -- Quiver
  w.subclassIDs[link] = o.sub or 2
  w.equipped[20 + bag - 1] = link -- CharacterBag0Slot math
  w.bagSizes[bag] = size
  w.bagFamilies[bag] = o.family or 1
  w.bags[bag] = {}
  return link
end

-- Put n units of link in an explicit quiver slot.
local function putAmmo(w, bag, slot, link, n)
  w.bags[bag] = w.bags[bag] or {}
  w.bags[bag][slot] = link
  w.stackCounts[bag .. ":" .. slot] = n
end

-- Stock the vendor shelf: link at merchant index with a gold price per
-- stackCount units, unlimited (-1) unless numAvailable says otherwise.
local function sellAmmo(w, index, link, o)
  o = o or {}
  w.merchantNum = math.max(w.merchantNum or 0, index)
  w.merchantAmmo[index] = {
    name = o.name or ("Ammo" .. index),
    price = o.price or 1000,
    stackCount = o.stackCount or w.maxStacks[link] or 200,
    numAvailable = (o.numAvailable ~= nil) and o.numAvailable or -1,
    isPurchasable = (o.isPurchasable ~= nil) and o.isPurchasable or true,
    isUsable = (o.isUsable ~= nil) and o.isUsable or true,
    hasExtendedCost = o.hasExtendedCost or false,
    link = link,
  }
  if o.maxStack then w.merchantMaxStack[index] = o.maxStack end
end

-- Hunter world: an ammo user with a 14-slot quiver and an empty shelf.
local function hunterWorld()
  local w = newWorld()
  w.usesAmmo = true
  w.ammoNeeded = true
  w.ammoSlotID = 0
  w.withTimer = true -- deferred Fill Ammo confirms run through world.deferred
  quiver(w, 1, 14)
  return w
end

-- 1. Defaults fill in on a fresh SavedVariables table.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  local o = ns.opts()
  check("default autoSell", o.autoSell == true)
  check("default autoRepair", o.autoRepair == true)
  check("default guildRepair", o.guildRepair == true)
  check("default announce", o.announce == true)
  check("default gap", o.oldGearIlvlGap == 30)
  check("default BoE excluded", o.oldGearBoE == false)
  check("default Warbound excluded", o.oldGearWarbound == false)
  check("no expansion pre-checked",
    o.sellLegion == false and o.sellClassic == false and o.sellMidnight == false)
  check("default keep disenchantable", o.keepDisenchantable == true)
  check("default compareAuction", o.compareAuction == true)
  check("default use macros off", o.useMacros == false)
end

-- 1b. An out-of-range gap (hand-edited SavedVariables) resets to the
-- slider range's default instead of redefining junk wholesale.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.db.oldGearIlvlGap = 5000
  check("gap above slider range reset", ns.opts().oldGearIlvlGap == 30)
  ns.db.oldGearIlvlGap = 0
  check("gap below slider range reset", ns.opts().oldGearIlvlGap == 30)
  ns.db.oldGearIlvlGap = 1
  check("gap of 1 sells anything worse", ns.opts().oldGearIlvlGap == 1)
  ns.db.oldGearIlvlGap = 45
  check("gap inside slider range kept", ns.opts().oldGearIlvlGap == 45)
end

-- 2. Money formatting.
do
  local w = newWorld()
  local ns = loadAddon(w)
  check("money gold", ns.moneyString(1234567) == "123g 45s")
  check("money silver", ns.moneyString(4567) == "45s 67c")
  check("money copper", ns.moneyString(89) == "89c")
  check("money zero", ns.moneyString(0) == "0c")
  check("money negative", ns.moneyString(-5) == "0c")
end

-- 2b. The visit line counts every item sold, whatever pile it came
-- from. Nil when nothing sold, so the close stays silent.
do
  local w = newWorld()
  local ns = loadAddon(w)
  check("visit grays", ns.visitLine(3, 450) == "sold 3 items for 4s 50c")
  check("visit single", ns.visitLine(1, 0) == "sold 1 item for 0c")
  check("visit mixed", ns.visitLine(3, 1450) == "sold 3 items for 14s 50c")
  check("visit nothing", ns.visitLine(0, 0) == nil)
end

-- 2c. Identical junk merges by item ID into summary groups with summed
-- quantity and total; links without a known ID merge by link.
do
  local w = newWorld()
  local ns = loadAddon(w)
  local a = "item:mergeA"
  local b = "item:mergeB"
  w.itemIDs[a], w.itemIDs[b] = 501, 502
  local groups = ns.mergeByID({
    { link = a, price = 100 }, { link = b, price = 50 },
    { link = a, price = 100 },
  })
  check("two groups", #groups == 2)
  check("first-seen order", groups[1].link == a and groups[2].link == b)
  check("summed quantity", groups[1].qty == 2)
  check("summed total", groups[1].total == 200)
  check("single row", ns.mergedLine(groups[2]) == "  " .. b .. " for 50c")
  check("merged row", ns.mergedLine(groups[1]) == "  2x " .. a .. " for 2s 0c")
  check("itemID known", ns.itemID(a) == 501)
  check("itemID unknown", ns.itemID("item:ghost") == nil)
end

-- 3. The sale happens on MERCHANT_SHOW; the one deferred line for the
-- visit lands on MERCHANT_CLOSED.
do
  local w = newWorld()
  w.junkCount = 3
  w.junkValue = 450
  w.repairCan = false
  loadAddon(w)
  clientLoaded(w)
  w.frame.onEvent(nil, "MERCHANT_SHOW")
  check("junk sold", w.junkSold == true)
  check("no chat before close", #w.printed == 0)
  w.frame.onEvent(nil, "MERCHANT_CLOSED")
  check("one line for the visit", w.printed[1] == "|cff66ccffVocVendor|r: sold 3 items for 4s 50c")
end

-- 4. Junk sells before repair, so the proceeds can pay for it.
do
  local w = newWorld()
  w.junkCount = 2
  w.junkValue = 100
  w.repairCost = 60
  w.repairCan = true
  w.money = 0 -- could not afford the repair without the junk gold
  local order = {}
  loadAddon(w)
  w.env.C_MerchantFrame.SellAllJunkItems = function()
    order[#order + 1] = "sell"
    w.junkSold = true
    w.money = w.money + w.junkValue
  end
  local origRepair = w.env.RepairAllItems
  w.env.RepairAllItems = function(useGuild)
    order[#order + 1] = "repair"
    return origRepair(useGuild)
  end
  clientLoaded(w)
  w.frame.onEvent(nil, "MERCHANT_SHOW")
  check("sell before repair", order[1] == "sell" and order[2] == "repair")
  check("repair happened", #w.repairs == 1)
end

-- 5. Auto-sell off: MERCHANT_SHOW does nothing.
do
  local w = newWorld()
  w.junkCount = 3
  w.repairCan = false
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().autoSell = false
  w.frame.onEvent(nil, "MERCHANT_SHOW")
  check("no auto sell", w.junkSold == false)
  check("no announce", #w.printed == 0)
end

-- 6. No junk, no sale, no line.
do
  local w = newWorld()
  w.junkCount = 0
  w.repairCan = false
  loadAddon(w)
  clientLoaded(w)
  w.frame.onEvent(nil, "MERCHANT_SHOW")
  check("no junk no sale", w.junkSold == false)
  check("no junk no announce", #w.printed == 0)
  check("no sound when empty", #w.playedSounds == 0)
end

-- 7. Auto-repair, personal gold.
do
  local w = newWorld()
  w.junkCount = 0
  w.repairCost = 250
  w.repairCan = true
  loadAddon(w)
  clientLoaded(w)
  w.frame.onEvent(nil, "MERCHANT_SHOW")
  check("personal repair", #w.repairs == 1 and w.repairs[1] == false)
  check("repair announce", w.printed[1] == "|cff66ccffVocVendor|r: repaired for 2s 50c")
  check("repair sound", w.playedSounds[1] == 7994)
end

-- 8. Guild funds first when the guild can repair.
do
  local w = newWorld()
  w.junkCount = 0
  w.repairCost = 250
  w.repairCan = true
  w.guildRepair = true
  loadAddon(w)
  clientLoaded(w)
  w.frame.onEvent(nil, "MERCHANT_SHOW")
  check("guild repair", #w.repairs == 1 and w.repairs[1] == true)
  check("guild announce", w.printed[1]:find("%(guild funds%)") ~= nil)
end

-- 9. Guild attempt that leaves damage falls back to personal gold.
do
  local w = newWorld()
  w.junkCount = 0
  w.repairCost = 250
  w.repairCan = true
  w.guildRepair = true
  w.guildCovers = false -- guild repair fails: damage remains
  loadAddon(w)
  clientLoaded(w)
  w.frame.onEvent(nil, "MERCHANT_SHOW")
  check("fallback repair count", #w.repairs == 2)
  check("fallback is personal", w.repairs[2] == false)
  check("fallback not guild-tagged", w.printed[1]:find("guild") == nil)
end

-- 10. Can't afford, no guild: silent, no repair.
do
  local w = newWorld()
  w.junkCount = 0
  w.repairCost = 250
  w.repairCan = true
  w.money = 10
  loadAddon(w)
  clientLoaded(w)
  w.frame.onEvent(nil, "MERCHANT_SHOW")
  check("no repair when broke", #w.repairs == 0)
  check("no announce when broke", #w.printed == 0)
end

-- 11. Merchant that can't repair: repair skipped, junk still sells.
do
  local w = newWorld()
  w.junkCount = 1
  w.junkValue = 10
  w.canRepair = false
  w.repairCan = true
  w.repairCost = 50
  loadAddon(w)
  clientLoaded(w)
  w.frame.onEvent(nil, "MERCHANT_SHOW")
  check("junk still sells", w.junkSold == true)
  check("no repair call", #w.repairs == 0)
end

-- 12. isOldGear: gap math against the equipped piece.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  local worn = gear(w, { slot = "INVTYPE_HEAD", level = 400 })
  w.equipped[1] = worn
  local old = gear(w, { slot = "INVTYPE_HEAD", level = 370 })   -- 30 below
  local fresh = gear(w, { slot = "INVTYPE_HEAD", level = 371 }) -- 29 below
  check("30 below is old", ns.isOldGear(old, 30) == true)
  check("29 below is not", ns.isOldGear(fresh, 30) == false)
end

-- 13. Two-slot: old only when below BOTH equipped rings.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  w.equipped[11] = gear(w, { slot = "INVTYPE_FINGER", level = 400 })
  w.equipped[12] = gear(w, { slot = "INVTYPE_FINGER", level = 350 })
  local betterThanWeak = gear(w, { slot = "INVTYPE_FINGER", level = 360 })
  local worseThanBoth = gear(w, { slot = "INVTYPE_FINGER", level = 315 })
  check("beats weak ring: keep", ns.isOldGear(betterThanWeak, 30) == false)
  check("below both: sell", ns.isOldGear(worseThanBoth, 30) == true)
end

-- 14. Exclusions: BoE, Warbound, heirloom, no price, uncached.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  w.equipped[1] = gear(w, { slot = "INVTYPE_HEAD", level = 400 })
  local boe = gear(w, { slot = "INVTYPE_HEAD", level = 300, bindType = 2 })
  local warb = gear(w, { slot = "INVTYPE_HEAD", level = 300, warbound = true })
  local heir = gear(w, { slot = "INVTYPE_HEAD", level = 300, rarity = 7 })
  local noprice = gear(w, { slot = "INVTYPE_HEAD", level = 300, price = 0 })
  local ghost = gear(w, { slot = "INVTYPE_HEAD", level = 300 })
  w.uncached[ghost] = true
  check("BoE excluded by default", ns.isOldGear(boe, 30) == false)
  check("Warbound excluded by default", ns.isOldGear(warb, 30) == false)
  check("heirloom excluded", ns.isOldGear(heir, 30) == false)
  check("no sell price excluded", ns.isOldGear(noprice, 30) == false)
  check("uncached skipped", ns.isOldGear(ghost, 30) == false)
  ns.opts().oldGearBoE = true
  ns.opts().oldGearWarbound = true
  check("BoE included when opted in", ns.isOldGear(boe, 30) == true)
  check("Warbound included when opted in", ns.isOldGear(warb, 30) == true)
end

-- 15. Pawn guest: never sell what Pawn flags as an upgrade.
do
  local w = newWorld()
  w.withPawn = true
  local ns = loadAddon(w)
  clientLoaded(w)
  w.equipped[1] = gear(w, { slot = "INVTYPE_HEAD", level = 400 })
  local flagged = gear(w, { slot = "INVTYPE_HEAD", level = 300 })
  w.pawnUpgrades[flagged] = true
  local plain = gear(w, { slot = "INVTYPE_HEAD", level = 300 })
  check("Pawn upgrade kept", ns.isOldGear(flagged, 30) == false)
  check("plain old gear sells", ns.isOldGear(plain, 30) == true)
end

-- 16. Non-equippables never qualify.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  w.equipped[1] = gear(w, { slot = "INVTYPE_HEAD", level = 400 })
  local trinketTool = gear(w, { slot = "", level = 1 }) -- no equip loc
  local potion = gear(w, { slot = "INVTYPE_HEAD", level = 1, classID = 0 })
  check("no equip loc rejected", ns.isOldGear(trinketTool, 30) == false)
  check("non gear class rejected", ns.isOldGear(potion, 30) == false)
end

-- 17. collectJunk: grays always; old gear only when opted in.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  w.junkCount = 2
  w.equipped[1] = gear(w, { slot = "INVTYPE_HEAD", level = 400 })
  putBag(w, gear(w, { slot = "INVTYPE_HEAD", level = 300 }))
  local junk = ns.collectJunk()
  check("grays counted", junk.grayCount == 2)
  check("old gear excluded by default", #junk.oldGear == 0)
  ns.opts().junkOldGear = true
  junk = ns.collectJunk()
  check("old gear included when opted in", #junk.oldGear == 1)
end

-- 18. Auto-sell with old gear in the definition: one combined sale.
do
  local w = newWorld()
  w.junkCount = 2
  w.junkValue = 450
  w.repairCan = false
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().junkOldGear = true
  w.equipped[1] = gear(w, { slot = "INVTYPE_HEAD", level = 400 })
  putBag(w, gear(w, { slot = "INVTYPE_HEAD", level = 300, price = 1000 }))
  w.frame.onEvent(nil, "MERCHANT_SHOW")
  check("grays sold", w.junkSold == true)
  check("old gear sold", #w.sold == 1)
  check("silent before close", #w.printed == 0)
  w.frame.onEvent(nil, "MERCHANT_CLOSED")
  check("one line for both piles",
    w.printed[1] == "|cff66ccffVocVendor|r: sold 3 items for 14s 50c")
end

-- 19. Native button hook: installs once, preserves Blizzard's click.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  w.repairCan = false
  w.frame.onEvent(nil, "MERCHANT_SHOW")
  w.frame.onEvent(nil, "MERCHANT_SHOW")
  check("hook installed", type(w.hookedClick.OnClick) == "function")
  check("original preserved", ns.blizzJunkClick == w.blizzClick)
  check("update hooked", type(w.hooks.MerchantFrame_Update) == "function")
end

-- 20. Native button, grays only: Blizzard's original click runs untouched.
do
  local w = newWorld()
  loadAddon(w)
  clientLoaded(w)
  w.junkCount = 2
  w.repairCan = false
  w.frame.onEvent(nil, "MERCHANT_SHOW")
  w.junkSold = false
  w.printed = {}
  w.blizzClicked = false
  w.hookedClick.OnClick(w.env.MerchantSellAllJunkButton)
  check("blizzard click runs", w.blizzClicked == true)
  check("no dry-run popup", #w.popups == 0)
end

-- 21. Native button with old gear: itemized dry-run, one confirm popup.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().junkOldGear = true
  w.junkCount = 3
  w.equipped[1] = gear(w, { slot = "INVTYPE_HEAD", level = 400 })
  local old1 = gear(w, { slot = "INVTYPE_HEAD", level = 300, price = 1200 })
  local old2 = gear(w, { slot = "INVTYPE_HEAD", level = 310, price = 800 })
  putBag(w, old1)
  putBag(w, old2)
  ns.opts().autoSell = false -- manual-only: keep the bags intact for the click
  ns.opts().autoRepair = false
  w.frame.onEvent(nil, "MERCHANT_SHOW") -- installs the button hook
  w.hookedClick.OnClick(w.env.MerchantSellAllJunkButton)
  check("dry-run header",
    w.printed[1] == "|cff66ccffVocVendor|r: junk to sell (3 gray, 2 old gear, 0 expansion):")
  check("dry-run merges by item",
    w.printed[2] == "  " .. old1 .. " for 12s 0c"
    and w.printed[3] == "  " .. old2 .. " for 8s 0c")
  check("one popup", #w.popups == 1)
  check("popup count", w.popups[1].a == 5)
  check("popup total", w.popups[1].b == "20s 0c")
  check("popup carries data",
    w.popups[1].data.grayCount == 3 and #w.popups[1].data.oldGear == 2
    and #w.popups[1].data.expJunk == 0)
  check("blizzard click skipped", w.blizzClicked == false)
end

-- 22. Popup confirm sells both piles; moved bag slots are skipped.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  w.junkCount = 2
  w.junkValue = 450
  w.equipped[1] = gear(w, { slot = "INVTYPE_HEAD", level = 400 })
  local old1 = gear(w, { slot = "INVTYPE_HEAD", level = 300, price = 1000 })
  local old2 = gear(w, { slot = "INVTYPE_HEAD", level = 310, price = 1000 })
  local b1, s1 = putBag(w, old1)
  local b2, s2 = putBag(w, old2)
  -- Bag shifted between dry-run and confirm: old2 moved away.
  w.bags[b2][s2] = gear(w, { slot = "INVTYPE_HEAD", level = 399 })
  ns.sellJunkNow({
    grayCount = 2,
    oldGear = {
      { link = old1, bag = b1, slot = s1, price = 1000 },
      { link = old2, bag = b2, slot = s2, price = 1000 },
    },
  })
  check("grays sold on confirm", w.junkSold == true)
  check("only matching slot sold", #w.sold == 1)
  check("right slot sold", w.sold[1].bag == b1 and w.sold[1].slot == s1)
  check("moved slot listed with reason",
    w.printed[1] == "|cff66ccffVocVendor|r: couldn't sell 1 item:"
    and w.printed[2] == "  " .. old2 .. " (moved)")
  check("silent before close", #w.printed == 2)
  w.frame.onEvent(nil, "MERCHANT_CLOSED")
  check("deferred confirm line",
    w.printed[3] == "|cff66ccffVocVendor|r: sold 3 items for 14s 50c")
end

-- 23. refreshJunkButton: enabled with old gear but no grays, off when empty.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().junkOldGear = true
  w.equipped[1] = gear(w, { slot = "INVTYPE_HEAD", level = 400 })
  putBag(w, gear(w, { slot = "INVTYPE_HEAD", level = 300 }))
  w.junkCount = 0
  ns.refreshJunkButton()
  check("enabled on old gear alone", w.buttonEnabled == true)
  w.bags[0] = {}
  ns.refreshJunkButton()
  check("disabled when empty", w.buttonEnabled == false)
end

-- 24. Slash: bare runs the button flow at a vendor, warns away from one.
do
  local w = newWorld()
  w.junkCount = 2
  loadAddon(w)
  clientLoaded(w)
  w.repairCan = false
  w.env.SlashCmdList.VOCVENDOR("off") -- manual-only mode
  w.repairCan = false
  w.frame.onEvent(nil, "MERCHANT_SHOW") -- installs the button hook
  w.junkSold = false
  w.blizzClicked = false
  w.env.SlashCmdList.VOCVENDOR("")
  check("slash runs button flow", w.blizzClicked == true)
  w.merchantOpen = false
  w.env.SlashCmdList.VOCVENDOR("")
  check("slash warns away", w.printed[#w.printed] == "|cff66ccffVocVendor|r: open a vendor first")
end

-- 25. Slash: on/off toggles auto-sell; repair triggers repair.
-- 26. Slash: on/off toggles auto-sell; repair triggers repair.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  w.env.SlashCmdList.VOCVENDOR("off")
  check("auto-sell off", ns.opts().autoSell == false)
  check("off announce names the re-enable command",
    w.printed[1] == "|cff66ccffVocVendor|r: auto-sell junk off (turn back on with /vv on)")
  check("off confirms with the checkbox pair (fallback: no OFF constant in the stub)",
    w.playedSounds[1] == 857)
  w.env.SlashCmdList.VOCVENDOR("on")
  check("auto-sell on", ns.opts().autoSell == true)
  check("on confirms with the SOUNDKIT constant", w.playedSounds[2] == 856)
  local before = #w.printed
  w.env.SlashCmdList.VOCVENDOR("help")
  check("/vv help lists every command", #w.printed == before + 1 + #ns.HELP)
  check("help names config and help last",
    ns.HELP[#ns.HELP - 1]:find("^/vv config") ~= nil and ns.HELP[#ns.HELP]:find("^/vv help") ~= nil
    and ns.HELP[#ns.HELP]:find("/vocvendor works too", 1, true) ~= nil)
  before = #w.printed
  w.env.SlashCmdList.VOCVENDOR("onn") -- typo: help, never a toggle
  check("unknown subcommand prints help", #w.printed == before + 1 + #ns.HELP)
  check("unknown subcommand never toggles", ns.opts().autoSell == true)
  check("help lists destroy",
    table.concat(ns.HELP, "\n"):find("/vv destroy", 1, true) ~= nil)
  check("short and long slash registered",
    w.env.SLASH_VOCVENDOR1 == "/vv" and w.env.SLASH_VOCVENDOR2 == "/vocvendor")
  w.repairCost = 100
  w.repairCan = true
  w.env.SlashCmdList.VOCVENDOR("repair")
  check("slash repair", #w.repairs == 1)
end

-- 27. Settings panel registers the expected controls.
do
  local w = newWorld()
  loadAddon(w)
  clientLoaded(w)
  check("category", w.settingsCategory == "VocVendor")
  check("autoSell setting", w.env.Settings and w.settingsReg["VocVendor_autoSell"] ~= nil)
  check("gap slider", w.settingsSliders == 1)
  check("gap default", w.settingsReg["VocVendor_oldGearIlvlGap"].default == 30)
  check("checkboxes", w.settingsChecks == 26)
  check("fill ammo setting", w.settingsReg["VocVendor_fillAmmo"] ~= nil)
  check("fill ammo default on", w.settingsReg["VocVendor_fillAmmo"].default == true)
  check("use macros setting", w.settingsReg["VocVendor_useMacros"] ~= nil)
  check("use macros default off", w.settingsReg["VocVendor_useMacros"].default == false)
  check("legion setting", w.settingsReg["VocVendor_sellLegion"] ~= nil)
  check("legion default off", w.settingsReg["VocVendor_sellLegion"].default == false)
  check("midnight current label",
    w.settingsReg["VocVendor_sellMidnight"].label:find("%(current%)") ~= nil)
  check("keep disenchantable setting", w.settingsReg["VocVendor_keepDisenchantable"] ~= nil)
  check("keep default", w.settingsReg["VocVendor_keepDisenchantable"].default == true)
  check("compare setting", w.settingsReg["VocVendor_compareAuction"] ~= nil)
  check("compare default", w.settingsReg["VocVendor_compareAuction"].default == true)
  check("vendor wins setting", w.settingsReg["VocVendor_sellVendorWins"] ~= nil)
  check("vendor wins default off", w.settingsReg["VocVendor_sellVendorWins"].default == false)
end

-- 27b. The compare row names the auction data in use.
do
  local w = newWorld()
  local ns = loadAddon(w)
  check("no guest names", #ns.priceSourceNames() == 0)
  check("no guests labeled no data", ns.priceSourceLabel() == "no data")
  w.env.Auctionator = { API = { v1 = {} } }
  w.env.TSM_API = {
    ToItemString = function() end,
    GetCustomPriceValue = function() end,
  }
  w.env.OEMarketInfo = function() end
  check("guest names in lookup order",
    table.concat(ns.priceSourceNames(), ",") == "Auctionator,TradeSkillMaster,Oribos Exchange")
  check("short guest label",
    ns.priceSourceLabel() == "Auctionator + TSM + Oribos")
  clientLoaded(w)
  check("compare row names guests",
    w.settingsReg["VocVendor_compareAuction"].label:find("Auctionator + TSM + Oribos", 1, true) ~= nil)
end
do
  local w = newWorld()
  loadAddon(w)
  clientLoaded(w)
  check("compare row admits no data",
    w.settingsReg["VocVendor_compareAuction"].label:find("(no data)", 1, true) ~= nil)
end

-- 28. Compartment click opens the addon's Settings category.
do
  local w = newWorld()
  loadAddon(w)
  clientLoaded(w)
  local opened = nil
  w.env.Settings.OpenToCategory = function(id) opened = id end
  check("compartment global", type(w.env.VocVendor_CompartmentClick) == "function")
  w.env.VocVendor_CompartmentClick("VocVendor", "LeftButton")
  check("compartment opens config", opened == 7)
  w.env.Settings = nil -- Settings API missing: say where, don't error
  w.env.VocVendor_CompartmentClick("VocVendor", "LeftButton")
  check("compartment fallback",
    w.printed[#w.printed] == "|cff66ccffVocVendor|r: open Settings > AddOns > VocVendor")
  -- Hover follows the tooltip contract: gold title, one line, the slash hint.
  local btn = {}
  w.env.VocVendor_CompartmentEnter("VocVendor", btn)
  check("compartment tooltip anchors to the button", w.gametip.owner == btn and w.gametip.shown == true)
  check("compartment tooltip title is gold", w.gametip.title == "VocVendor"
    and w.gametip.titleColor[1] == 1 and w.gametip.titleColor[2] == 0.82)
  check("compartment tooltip teaches the slash", #w.gametip.lines == 2
    and w.gametip.lines[2]:find("/vv", 1, true) ~= nil)
  w.env.VocVendor_CompartmentLeave("VocVendor", btn)
  check("compartment leave hides the tooltip", w.gametip.shown == false)
end

-- 28b. Settings registration retries at PLAYER_LOGIN when the API was
-- late, and never registers twice.
do
  local w = newWorld()
  local ns = loadAddon(w)
  local S = w.env.Settings
  w.env.Settings = nil
  clientLoaded(w)
  check("no Settings at ADDON_LOADED: nothing built", ns.settingsBuilt == false)
  w.env.Settings = S
  w.frame.onEvent(nil, "PLAYER_LOGIN")
  check("PLAYER_LOGIN builds the panel", ns.settingsBuilt == true and w.settingsCategory == "VocVendor")
  local n = w.settingsChecks
  w.frame.onEvent(nil, "PLAYER_LOGIN")
  check("built once", w.settingsChecks == n)
end

-- 29. Auto-sell confirms with the merchant click, even unannounced.
do
  local w = newWorld()
  w.junkCount = 3
  w.junkValue = 450
  w.repairCan = false
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().announce = false
  w.frame.onEvent(nil, "MERCHANT_SHOW")
  check("sell sound without announce", w.playedSounds[1] == 856)
  check("no chat before close", #w.printed == 0)
  w.frame.onEvent(nil, "MERCHANT_CLOSED")
  check("no chat after close when unannounced", #w.printed == 0)
end

-- 30. Popup confirm plays the numeric fallback when SOUNDKIT renames.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  w.env.SOUNDKIT = {} -- Blizzard renamed the constant: fallback covers it
  w.junkCount = 2
  w.junkValue = 450
  ns.sellJunkNow({ grayCount = 2, oldGear = {} })
  check("fallback sound", w.playedSounds[1] == 856)
end

-- 31. Manual no-ops answer instead of staying silent.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  w.junkCount = 0
  w.repairCan = false
  w.env.SlashCmdList.VOCVENDOR("")
  check("nothing to sell", w.printed[1] == "|cff66ccffVocVendor|r: nothing to sell")
  check("native click skipped when empty", w.blizzClicked == false)
  check("repairNow reports nothing", ns.repairNow() == false)
  w.env.SlashCmdList.VOCVENDOR("repair")
  check("nothing to repair", w.printed[2] == "|cff66ccffVocVendor|r: nothing to repair")
  w.merchantOpen = false
  w.env.SlashCmdList.VOCVENDOR("repair")
  check("repair away from vendor",
    w.printed[3] == "|cff66ccffVocVendor|r: open a vendor first")
  w.merchantOpen = true
  w.repairCost = 100
  w.repairCan = true
  w.env.SlashCmdList.VOCVENDOR("repair")
  check("repair success announces",
    w.printed[4] == "|cff66ccffVocVendor|r: repaired for 1s 0c")
end

-- 32. Equipment-set safeguard: set gear is never collected, never sold.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().junkOldGear = true
  w.equipped[1] = gear(w, { slot = "INVTYPE_HEAD", level = 400 })
  local kept = gear(w, { slot = "INVTYPE_HEAD", level = 300, price = 1000 })
  local kb, ks = putBag(w, kept)
  w.equipSets[kb .. ":" .. ks] = true
  local free = gear(w, { slot = "INVTYPE_HEAD", level = 300, price = 1000 })
  local fb, fs = putBag(w, free)
  local junk = ns.collectJunk()
  check("set gear excluded from collection", #junk.oldGear == 1)
  check("free gear still collected", junk.oldGear[1].link == free)
  local n = ns.sellOldGearItems({
    { link = kept, bag = kb, slot = ks, price = 1000 },
    { link = free, bag = fb, slot = fs, price = 1000 },
  })
  check("set gear skipped at sell", n == 1 and #w.sold == 1)
  check("free gear sold", w.sold[1].bag == fb and w.sold[1].slot == fs)
end

-- 33. Missing or broken equipment-set API keeps old gear (fail closed).
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().junkOldGear = true
  w.equipped[1] = gear(w, { slot = "INVTYPE_HEAD", level = 400 })
  putBag(w, gear(w, { slot = "INVTYPE_HEAD", level = 300 }))
  w.env.C_Container.GetContainerItemEquipmentSetInfo = nil
  check("missing API keeps the item", ns.inEquipmentSet(0, 1) == true)
  check("nothing collected without the API", #ns.collectJunk().oldGear == 0)
  w.env.C_Container.GetContainerItemEquipmentSetInfo = function() error("boom") end
  check("erroring API keeps the item", ns.inEquipmentSet(0, 1) == true)
end

-- 34. Enchanter with the toggle on: DE-able old gear is kept, not sold.
do
  local w = newWorld()
  w.canDE = true
  w.repairCan = false
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().junkOldGear = true
  w.equipped[1] = gear(w, { slot = "INVTYPE_HEAD", level = 400 })
  local old = gear(w, { slot = "INVTYPE_HEAD", level = 300, price = 1000 })
  putBag(w, old)
  check("DE-able old gear excluded", ns.isOldGear(old, 30) == false)
  check("ignoring DE it qualifies", ns.isOldGear(old, 30, true) == true)
  check("kept line", ns.keptLine(ns.collectKeptDisenchantables()) == "kept 1 for disenchant")
  check("no kept line when empty", ns.keptLine({}) == nil)
  w.frame.onEvent(nil, "MERCHANT_SHOW")
  check("kept gear not sold", #w.sold == 0)
  check("window opened for kept gear", ns.deWindow ~= nil and ns.deWindow:IsShown())
  check("one row for one kept item", #ns.deRows == 1)
  check("row holds the kept link", ns.deRows[1].deLink == old)
  check("no kept chat: the window is the notice", #w.printed == 0)
  check("window confirms open", w.playedSounds[1] == 850)
end

-- 35. Toggle off: the same gear sells like any other old gear.
do
  local w = newWorld()
  w.canDE = true
  w.repairCan = false
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().junkOldGear = true
  ns.opts().keepDisenchantable = false
  w.equipped[1] = gear(w, { slot = "INVTYPE_HEAD", level = 400 })
  putBag(w, gear(w, { slot = "INVTYPE_HEAD", level = 300, price = 1000 }))
  check("nothing kept when toggled off", #ns.collectKeptDisenchantables() == 0)
  w.frame.onEvent(nil, "MERCHANT_SHOW")
  check("old gear sold when toggled off", #w.sold == 1)
  w.frame.onEvent(nil, "MERCHANT_CLOSED")
  check("sold announce, no kept line",
    #w.printed == 1 and w.printed[1] == "|cff66ccffVocVendor|r: sold 1 item for 10s 0c")
  check("no disenchant window without kept gear",
    ns.deWindow == nil or not ns.deWindow:IsShown())
end

-- 36. Non-enchanter: the toggle is inert, sales unchanged.
do
  local w = newWorld()
  w.repairCan = false
  local ns = loadAddon(w)
  clientLoaded(w)
  check("not an enchanter", ns.canDisenchant() == false)
  ns.opts().junkOldGear = true
  w.equipped[1] = gear(w, { slot = "INVTYPE_HEAD", level = 400 })
  putBag(w, gear(w, { slot = "INVTYPE_HEAD", level = 300, price = 1000 }))
  check("nothing kept for non-enchanter", #ns.collectKeptDisenchantables() == 0)
  w.frame.onEvent(nil, "MERCHANT_SHOW")
  check("old gear still sells", #w.sold == 1)
  check("silent before close", #w.printed == 0)
  w.frame.onEvent(nil, "MERCHANT_CLOSED")
  check("one line, no kept line", #w.printed == 1)
  check("no disenchant window for non-enchanters",
    ns.deWindow == nil or not ns.deWindow:IsShown())
end

-- 37. Missing or broken spellbook API keeps selling (fail closed).
do
  local w = newWorld()
  w.canDE = true
  w.repairCan = false
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().junkOldGear = true
  w.equipped[1] = gear(w, { slot = "INVTYPE_HEAD", level = 400 })
  putBag(w, gear(w, { slot = "INVTYPE_HEAD", level = 300 }))
  w.env.C_SpellBook = nil
  check("missing API is not an enchanter", ns.canDisenchant() == false)
  check("missing API keeps nothing", #ns.collectKeptDisenchantables() == 0)
  w.frame.onEvent(nil, "MERCHANT_SHOW")
  check("missing API still sells", #w.sold == 1)
end
do
  local w = newWorld()
  w.canDE = true
  w.repairCan = false
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().junkOldGear = true
  w.equipped[1] = gear(w, { slot = "INVTYPE_HEAD", level = 400 })
  putBag(w, gear(w, { slot = "INVTYPE_HEAD", level = 300 }))
  w.env.C_SpellBook = { ContainsAnyDisenchantSpell = function() error("boom") end }
  check("erroring API is not an enchanter", ns.canDisenchant() == false)
  w.frame.onEvent(nil, "MERCHANT_SHOW")
  check("erroring API still sells", #w.sold == 1)
end

-- 38. Disenchantable heuristic: uncommon, rare, or epic weapons/armor only.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  local epic = gear(w, { slot = "INVTYPE_HEAD", level = 300 })
  local rare = gear(w, { slot = "INVTYPE_HEAD", level = 300, rarity = 3 })
  local common = gear(w, { slot = "INVTYPE_HEAD", level = 300, rarity = 1 })
  local heir = gear(w, { slot = "INVTYPE_HEAD", level = 300, rarity = 7 })
  local noprice = gear(w, { slot = "INVTYPE_HEAD", level = 300, price = 0 })
  local ghost = gear(w, { slot = "INVTYPE_HEAD", level = 300 })
  w.uncached[ghost] = true
  local potion = gear(w, { slot = "INVTYPE_HEAD", level = 300, classID = 0 })
  local tool = gear(w, { slot = "", level = 300 })
  check("epic disenchantable", ns.isDisenchantable(epic) == true)
  check("rare disenchantable", ns.isDisenchantable(rare) == true)
  check("common is not", ns.isDisenchantable(common) == false)
  check("heirloom is not", ns.isDisenchantable(heir) == false)
  check("no price is not", ns.isDisenchantable(noprice) == false)
  check("uncached is not", ns.isDisenchantable(ghost) == false)
  check("non gear is not", ns.isDisenchantable(potion) == false)
  check("no equip loc is not", ns.isDisenchantable(tool) == false)
end

-- 39. Manual sale with only kept gear: answers kept, runs no sale.
do
  local w = newWorld()
  w.canDE = true
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().junkOldGear = true
  ns.opts().autoSell = false
  ns.opts().autoRepair = false
  w.equipped[1] = gear(w, { slot = "INVTYPE_HEAD", level = 400 })
  putBag(w, gear(w, { slot = "INVTYPE_HEAD", level = 300 }))
  w.frame.onEvent(nil, "MERCHANT_SHOW") -- installs the button hook
  w.env.SlashCmdList.VOCVENDOR("")
  check("manual kept opens the window", ns.deWindow ~= nil and ns.deWindow:IsShown())
  check("manual kept lists the item", #ns.deRows == 1)
  check("no kept chat on manual sale", #w.printed == 0)
  check("native click skipped when only kept", w.blizzClicked == false)
  check("no popup when only kept", #w.popups == 0)
end

-- 40. Dry-run mixes: common old gear sells, epic old gear is kept.
do
  local w = newWorld()
  w.canDE = true
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().junkOldGear = true
  ns.opts().autoSell = false
  ns.opts().autoRepair = false
  w.equipped[1] = gear(w, { slot = "INVTYPE_HEAD", level = 400 })
  local commonOld = gear(w, { slot = "INVTYPE_HEAD", level = 300, price = 1200, rarity = 1 })
  putBag(w, commonOld)
  putBag(w, gear(w, { slot = "INVTYPE_HEAD", level = 300, price = 800 }))
  w.frame.onEvent(nil, "MERCHANT_SHOW") -- installs the button hook
  w.hookedClick.OnClick(w.env.MerchantSellAllJunkButton)
  check("dry-run sells only the common",
    w.printed[1] == "|cff66ccffVocVendor|r: junk to sell (0 gray, 1 old gear, 0 expansion):")
  check("dry-run merges the common", w.printed[2] == "  " .. commonOld .. " for 12s 0c")
  check("dry-run opens the disenchant window", ns.deWindow ~= nil and ns.deWindow:IsShown())
  check("window lists only the kept epic", #ns.deRows == 1)
  check("no kept chat beside the window", #w.printed == 2)
  check("one popup for the common", #w.popups == 1 and w.popups[1].a == 1)
  check("popup totals the common", w.popups[1].b == "12s 0c")
  check("blizzard click skipped", w.blizzClicked == false)
end

-- 41. Popup confirm also reports what was kept.
do
  local w = newWorld()
  w.canDE = true
  w.junkCount = 2
  w.junkValue = 450
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().junkOldGear = true
  w.equipped[1] = gear(w, { slot = "INVTYPE_HEAD", level = 400 })
  putBag(w, gear(w, { slot = "INVTYPE_HEAD", level = 300 }))
  ns.sellJunkNow({ grayCount = 2, oldGear = {} })
  check("confirm stays silent before close", #w.printed == 0)
  w.frame.onEvent(nil, "MERCHANT_CLOSED")
  check("confirm line deferred to close",
    w.printed[1] == "|cff66ccffVocVendor|r: sold 2 items for 4s 50c")
  check("confirm opens the window for kept gear",
    ns.deWindow ~= nil and ns.deWindow:IsShown())
  check("confirm lists the kept item", #ns.deRows == 1)
end

-- 42. Row click arms a Disenchant macro for the item's slot, then clears.
do
  local w = newWorld()
  w.canDE = true
  w.repairCan = false
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().junkOldGear = true
  ns.opts().announce = false -- the window opens regardless of announce
  w.equipped[1] = gear(w, { slot = "INVTYPE_HEAD", level = 400 })
  local old = gear(w, { slot = "INVTYPE_HEAD", level = 300, price = 1000 })
  putBag(w, old)
  w.frame.onEvent(nil, "MERCHANT_SHOW")
  check("window opens unannounced", ns.deWindow:IsShown() and #w.printed == 0)
  check("row shows the kept link", ns.deRows[1].text.text == old)
  local row = ns.deRows[1]
  row.scripts.PreClick(row, "LeftButton", true)
  check("row arms a macro", row.attrs.type == "macro")
  check("macro casts Disenchant on the slot",
    row.attrs.macrotext == "/cast Disenchant\n/use 0 1")
  row.scripts.PostClick(row)
  check("macro cleared after click", row.attrs.type == nil)
  row.scripts.OnClick(row, "LeftButton", false)
  check("row click confirms with sound", w.playedSounds[#w.playedSounds] == 856)
end

-- 43. Stale slots re-resolve by link; vanished links disarm the click.
do
  local w = newWorld()
  w.canDE = true
  w.repairCan = false
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().junkOldGear = true
  w.equipped[1] = gear(w, { slot = "INVTYPE_HEAD", level = 400 })
  local old = gear(w, { slot = "INVTYPE_HEAD", level = 300, price = 1000 })
  putBag(w, old)
  w.frame.onEvent(nil, "MERCHANT_SHOW")
  local row = ns.deRows[1]
  -- Bag shifted: another item sits in slot 1, the kept item in slot 2.
  local other = gear(w, { slot = "INVTYPE_HEAD", level = 399 })
  w.bags[0][1] = other
  w.bags[0][2] = old
  row.scripts.PreClick(row, "LeftButton", true)
  check("click follows the link", row.attrs.macrotext == "/cast Disenchant\n/use 0 2")
  w.bags[0][2] = other -- the kept item left the bags entirely
  row.scripts.PreClick(row, "LeftButton", true)
  check("vanished link disarms the click", row.attrs.type == nil)
end

-- 44. Bag updates empty the list: disenchant everything, window closes.
do
  local w = newWorld()
  w.canDE = true
  w.repairCan = false
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().junkOldGear = true
  w.equipped[1] = gear(w, { slot = "INVTYPE_HEAD", level = 400 })
  putBag(w, gear(w, { slot = "INVTYPE_HEAD", level = 300, price = 1000 }))
  w.frame.onEvent(nil, "MERCHANT_SHOW")
  check("window open before disenchanting", ns.deWindow:IsShown())
  check("bag update registered", w.frame.events.BAG_UPDATE == true)
  w.bags[0] = {} -- the item is disenchanted: gone from the bags
  w.frame.onEvent(nil, "BAG_UPDATE")
  check("window closes when emptied", not ns.deWindow:IsShown())
  check("close confirms", w.playedSounds[#w.playedSounds] == 851)
end

-- 45. Slash reopens the list anywhere; empty bags answer instead.
do
  local w = newWorld()
  w.canDE = true
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().junkOldGear = true
  w.equipped[1] = gear(w, { slot = "INVTYPE_HEAD", level = 400 })
  putBag(w, gear(w, { slot = "INVTYPE_HEAD", level = 300, price = 1000 }))
  w.env.SlashCmdList.VOCVENDOR("disenchant")
  check("slash opens the list", ns.deWindow:IsShown() and #ns.deRows == 1)
  w.bags[0] = {}
  if ns.deWindow:IsShown() then ns.deWindow:Hide() end
  w.playedSounds = {}
  w.env.SlashCmdList.VOCVENDOR("disenchant")
  check("empty list answers",
    w.printed[#w.printed] == "|cff66ccffVocVendor|r: nothing to disenchant")
  check("help lists disenchant",
    table.concat(ns.HELP, "\n"):find("/vv disenchant", 1, true) ~= nil)
end

-- 46. No secure buttons: the kept report falls back to chat.
do
  local w = newWorld()
  w.canDE = true
  w.repairCan = false
  w.noSecure = true
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().junkOldGear = true
  w.equipped[1] = gear(w, { slot = "INVTYPE_HEAD", level = 400 })
  putBag(w, gear(w, { slot = "INVTYPE_HEAD", level = 300, price = 1000 }))
  w.frame.onEvent(nil, "MERCHANT_SHOW")
  check("fallback chat", w.printed[1] == "|cff66ccffVocVendor|r: kept 1 for disenchant")
  check("no rows without secure buttons", #ns.deRows == 0)
end

-- 47. Combat: clicks arm nothing, the list stays put.
do
  local w = newWorld()
  w.canDE = true
  w.repairCan = false
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().junkOldGear = true
  w.equipped[1] = gear(w, { slot = "INVTYPE_HEAD", level = 400 })
  putBag(w, gear(w, { slot = "INVTYPE_HEAD", level = 300, price = 1000 }))
  w.frame.onEvent(nil, "MERCHANT_SHOW")
  local row = ns.deRows[1]
  w.combat = true
  row.scripts.PreClick(row, "LeftButton", true)
  check("combat click arms nothing", row.attrs.type == nil)
  check("combat click says so",
    w.printed[#w.printed] == "|cff66ccffVocVendor|r: can't disenchant during combat")
  w.frame.onEvent(nil, "BAG_UPDATE") -- combat refresh leaves the list alone
  check("combat bag update keeps the list", ns.deWindow:IsShown())
  check("combat show falls back to chat",
    ns.refreshDEWindow(ns.collectKeptDisenchantables()) == nil)
end

-- 48. Compartment click opens the list while kept gear waits.
do
  local w = newWorld()
  w.canDE = true
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().junkOldGear = true
  w.equipped[1] = gear(w, { slot = "INVTYPE_HEAD", level = 400 })
  putBag(w, gear(w, { slot = "INVTYPE_HEAD", level = 300, price = 1000 }))
  local opened = nil
  w.env.Settings.OpenToCategory = function(id) opened = id end
  w.env.VocVendor_CompartmentClick("VocVendor", "LeftButton")
  check("compartment opens the list", ns.deWindow:IsShown())
  check("compartment skips settings when items wait", opened == nil)
  w.bags[0] = {}
  if ns.deWindow:IsShown() then ns.deWindow:Hide() end
  w.env.VocVendor_CompartmentClick("VocVendor", "LeftButton")
  check("compartment opens settings when empty", opened == 7)
end

-- 49. Legendary and artifact gear is never listed for disenchant: the
-- Disenchant spell targets uncommon, rare, and epic weapons/armor only.
-- (Screenshot regression: artifact weapons opened the disenchant list.)
do
  local w = newWorld()
  w.canDE = true
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().junkOldGear = true
  w.equipped[1] = gear(w, { slot = "INVTYPE_HEAD", level = 400 })
  local legendary = gear(w, { slot = "INVTYPE_HEAD", level = 300, rarity = 5 })
  local artifact = gear(w, { slot = "INVTYPE_HEAD", level = 300, rarity = 6 })
  local epic = gear(w, { slot = "INVTYPE_HEAD", level = 300, rarity = 4 })
  check("legendary is not disenchantable", ns.isDisenchantable(legendary) == false)
  check("artifact is not disenchantable", ns.isDisenchantable(artifact) == false)
  check("epic still is", ns.isDisenchantable(epic) == true)
  putBag(w, artifact)
  putBag(w, legendary)
  check("no artifact or legendary kept for disenchant",
    #ns.collectKeptDisenchantables() == 0)
  check("artifact and legendary sell as old gear",
    #ns.collectJunk().oldGear == 2)
end

-- 50. Slots the vendor will not buy are never collected or sold.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().junkOldGear = true
  w.equipped[1] = gear(w, { slot = "INVTYPE_HEAD", level = 400 })
  local refused = gear(w, { slot = "INVTYPE_HEAD", level = 300, price = 1000 })
  local rb, rs = putBag(w, refused)
  w.noValues[rb .. ":" .. rs] = true
  local wanted = gear(w, { slot = "INVTYPE_HEAD", level = 300, price = 1000 })
  local wb, ws = putBag(w, wanted)
  check("slot without value detected", ns.slotHasValue(rb, rs) == false)
  check("slot with value detected", ns.slotHasValue(wb, ws) == true)
  local junk = ns.collectJunk()
  check("refused slot not collected",
    #junk.oldGear == 1 and junk.oldGear[1].link == wanted)
  local n = ns.sellOldGearItems({
    { link = refused, bag = rb, slot = rs, price = 1000 },
    { link = wanted, bag = wb, slot = ws, price = 1000 },
  })
  check("refused slot not sold at confirm", n == 1 and #w.sold == 1)
  check("wanted slot sold", w.sold[1].bag == wb and w.sold[1].slot == ws)
end

-- 51. Missing container value API keeps old gear (fail closed).
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().junkOldGear = true
  w.equipped[1] = gear(w, { slot = "INVTYPE_HEAD", level = 400 })
  putBag(w, gear(w, { slot = "INVTYPE_HEAD", level = 300 }))
  w.noContainerInfo = true -- GetContainerItemInfo returns nothing
  check("missing value API keeps the item", ns.slotHasValue(0, 1) == false)
  check("nothing collected without the API", #ns.collectJunk().oldGear == 0)
end

-- 52. A failing click no longer vetoes the visit: everything else
-- still sells, the failure gets one second chance, and a genuine
-- refusal reports once.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().junkOldGear = true
  w.equipped[1] = gear(w, { slot = "INVTYPE_HEAD", level = 400 })
  local first = gear(w, { slot = "INVTYPE_HEAD", level = 300, price = 1000 })
  local bad = gear(w, { slot = "INVTYPE_HEAD", level = 310, price = 1000 })
  local after = gear(w, { slot = "INVTYPE_HEAD", level = 320, price = 1000 })
  local b1, s1 = putBag(w, first)
  local b2, s2 = putBag(w, bad)
  local b3, s3 = putBag(w, after)
  w.sellErrors[b2 .. ":" .. s2] = true -- the click errors, both passes
  local n, value, leftover = ns.sellOldGearItems({
    { link = first, bag = b1, slot = s1, price = 1000 },
    { link = bad, bag = b2, slot = s2, price = 1000 },
    { link = after, bag = b3, slot = s3, price = 1000 },
  })
  check("both sellable items sold", n == 2 and value == 2000)
  check("later items still attempted", #w.sold == 2)
  check("failing item listed once", #leftover == 1 and leftover[1].link == bad)
  check("failing reason", leftover[1].reason == "sell failed")
  ns.reportLeftover(leftover)
  check("leftover header",
    w.printed[1] == "|cff66ccffVocVendor|r: couldn't sell 1 item:")
  check("leftover row names the reason",
    w.printed[2] == "  " .. bad .. " (sell failed)")
  check("empty leftover stays silent",
    (function() local before = #w.printed ns.reportLeftover({}) return #w.printed == before end)())
end

-- 53. An item the click leaves behind gets one second chance, then
-- reports; a transient refusal heals on the retry and sells.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().junkOldGear = true
  w.equipped[1] = gear(w, { slot = "INVTYPE_HEAD", level = 400 })
  local stuck = gear(w, { slot = "INVTYPE_HEAD", level = 300, price = 1000 })
  local sb, ss = putBag(w, stuck)
  local good = gear(w, { slot = "INVTYPE_HEAD", level = 310, price = 1000 })
  local gb, gs = putBag(w, good)
  w.stuck[sb .. ":" .. ss] = true -- click runs but the slot keeps the item
  local n, _, leftover = ns.sellOldGearItems({
    { link = stuck, bag = sb, slot = ss, price = 1000 },
    { link = good, bag = gb, slot = gs, price = 1000 },
  })
  check("good item still sells", n == 1)
  check("one second chance, not a loop", #w.sold == 3)
  check("stuck reported once",
    #leftover == 1 and leftover[1].reason == "still in bags")
  -- Transient: the first click is silently skipped, the retry sells.
  local t = newWorld()
  local nst = loadAddon(t)
  clientLoaded(t)
  nst.opts().junkOldGear = true
  t.equipped[1] = gear(t, { slot = "INVTYPE_HEAD", level = 400 })
  local flaky = gear(t, { slot = "INVTYPE_HEAD", level = 300, price = 1000 })
  local fb, fs = putBag(t, flaky)
  local next = gear(t, { slot = "INVTYPE_HEAD", level = 310, price = 1000 })
  local nb, nsl = putBag(t, next)
  t.clickFails[fb .. ":" .. fs] = 1
  local tn, _, tleft = nst.sellOldGearItems({
    { link = flaky, bag = fb, slot = fs, price = 1000 },
    { link = next, bag = nb, slot = nsl, price = 1000 },
  })
  check("transient heals on retry", tn == 2 and #tleft == 0)
  check("nothing left behind", #t.sold == 2)
end

-- 54. Collection gate: uncollected appearances, toys, and pets never
-- count as old gear. Collected ones sell like anything else.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().junkOldGear = true
  w.equipped[1] = gear(w, { slot = "INVTYPE_HEAD", level = 400 })
  local cosmetic = gear(w, { slot = "INVTYPE_HEAD", level = 300 })
  w.cosmetic[w.itemIDs[cosmetic]] = true
  w.noTransmog[cosmetic] = true
  check("unknown appearance kept", ns.isUncollectedCollectible(cosmetic) == true)
  check("unknown appearance never old gear", ns.isOldGear(cosmetic, 30) == false)
  w.noTransmog[cosmetic] = nil -- appearance learned since
  check("known appearance sells", ns.isOldGear(cosmetic, 30) == true)
  local toy = gear(w, { slot = "INVTYPE_HEAD", level = 300 })
  w.toyInfo[w.itemIDs[toy]] = 1 -- the toy journal knows this item
  check("unowned toy kept", ns.isUncollectedCollectible(toy) == true)
  w.ownedToys[w.itemIDs[toy]] = true
  check("owned toy sells", ns.isUncollectedCollectible(toy) == false)
  local pet = gear(w, { slot = "INVTYPE_HEAD", level = 300 })
  w.petSpecies[w.itemIDs[pet]] = 77
  check("uncollected pet kept", ns.isUncollectedCollectible(pet) == true)
  check("uncollected pet never old gear", ns.isOldGear(pet, 30) == false)
  w.petOwned[77] = true -- duplicate of a collected pet
  check("collected pet sells", ns.isUncollectedCollectible(pet) == false)
  check("ordinary gear unaffected", ns.isUncollectedCollectible(
    gear(w, { slot = "INVTYPE_HEAD", level = 300 })) == false)
end

-- 55. Collection gate fails closed: a missing or broken API keeps.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  local link = gear(w, { slot = "INVTYPE_HEAD", level = 300 })
  w.env.C_TransmogCollection = nil
  w.cosmetic[w.itemIDs[link]] = true
  check("missing appearance API keeps", ns.isUncollectedCollectible(link) == true)
  w.env.C_TransmogCollection = { PlayerHasTransmogByItemInfo = function() error("boom") end }
  check("erroring appearance API keeps", ns.isUncollectedCollectible(link) == true)
end

-- 56. Rival detection: a loaded same-job addon warns once and pauses
-- auto-sell, naming the exact re-enable command.
do
  local w = newWorld()
  local ns = loadAddon(w)
  w.loadedAddons.Scrap = true
  clientLoaded(w) -- ADDON_LOADED fires the check
  check("rival found", ns.findRival() == "Scrap")
  check("rival pauses auto-sell", ns.opts().autoSell == false)
  check("rival names the re-enable",
    w.printed[1] == "|cff66ccffVocVendor|r: Scrap also sells junk: auto-sell paused (turn back on with /vv on)")
  w.frame.onEvent(nil, "PLAYER_LOGIN")
  check("warned once", #w.printed == 1)
  w.env.SlashCmdList.VOCVENDOR("on") -- the player takes it back
  check("re-enable works", ns.opts().autoSell == true)
  check("still warned once", #w.printed == 2)
end

-- 57. No rival, no warning, nothing touched.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  w.frame.onEvent(nil, "PLAYER_LOGIN")
  check("no rival", ns.findRival() == nil)
  check("auto-sell untouched", ns.opts().autoSell == true)
  check("silent without rival", #w.printed == 0)
end

-- 58. Two visits, two lines: the visit count resets on close.
do
  local w = newWorld()
  w.junkCount = 1
  w.junkValue = 100
  w.repairCan = false
  loadAddon(w)
  clientLoaded(w)
  w.frame.onEvent(nil, "MERCHANT_SHOW")
  w.frame.onEvent(nil, "MERCHANT_CLOSED")
  check("first visit one line",
    #w.printed == 1 and w.printed[1] == "|cff66ccffVocVendor|r: sold 1 item for 1s 0c")
  w.junkCount = 2
  w.junkValue = 50
  w.frame.onEvent(nil, "MERCHANT_SHOW")
  w.frame.onEvent(nil, "MERCHANT_CLOSED")
  check("second visit one line",
    #w.printed == 2 and w.printed[2] == "|cff66ccffVocVendor|r: sold 2 items for 50c")
end

-- 59. Auction math: net-of-cut comparison across vendor, auction, disenchant.
do
  local w = newWorld()
  local ns = loadAddon(w)
  check("net cuts 5 percent", ns.auctionNet(100) == 95)
  check("net floors", ns.auctionNet(101) == 95)
  check("net zero", ns.auctionNet(0) == 0)
  check("net nil", ns.auctionNet(nil) == 0)
  check("no data vendors", ns.compareItem(1000, nil, nil) == "vendor")
  check("tie vendors", ns.compareItem(1000, 1052, nil) == "vendor")
  check("auction wins", ns.compareItem(1000, 2000, nil) == "auction")
  check("losing auction vendors", ns.compareItem(1000, 500, nil) == "vendor")
  check("disenchant wins", ns.compareItem(1000, nil, 2000) == "disenchant")
  check("best of three disenchant", ns.compareItem(1000, 2000, 3000) == "disenchant")
  check("best of three auction", ns.compareItem(1000, 3000, 2000) == "auction")
end

-- 60. Price providers: Auctionator first, then TSM, then Oribos; broken
-- guests never break the lookup.
do
  local w = newWorld()
  local ns = loadAddon(w)
  w.itemIDs["item:priced"] = 777
  w.env.Auctionator = { API = { v1 = {
    GetAuctionPriceByItemID = function(_, id) return id == 777 and 3000 or nil end,
    GetAuctionPriceByItemLink = function() return 2500 end,
  } } }
  check("auctionator by ID", ns.getAuctionPrice("item:priced") == 3000)
  w.env.Auctionator.API.v1.GetAuctionPriceByItemID = nil
  check("auctionator by link", ns.getAuctionPrice("item:priced") == 2500)
  w.env.Auctionator.API.v1.GetAuctionPriceByItemLink = function() error("boom") end
  w.env.TSM_API = {
    ToItemString = function(link) return "i:" .. link end,
    GetCustomPriceValue = function() return 2000 end,
  }
  check("erroring guest falls through to TSM", ns.getAuctionPrice("item:priced") == 2000)
  w.env.TSM_API.ToItemString = function() error("boom") end
  w.env.OEMarketInfo = function(link, info) info.market = 1500 end
  check("broken TSM falls through to Oribos", ns.getAuctionPrice("item:priced") == 1500)
  w.env.OEMarketInfo = function() error("boom") end
  check("all broken means no opinion", ns.getAuctionPrice("item:priced") == nil)
  check("no guests means no opinion", ns.getAuctionPrice("item:ghost") == nil)
end

-- 61. Disenchant value comes from Auctionator's DE data, guarded too.
do
  local w = newWorld()
  local ns = loadAddon(w)
  check("no DE data", ns.getDisenchantValue("item:de") == nil)
  w.itemIDs["item:de"] = 888
  w.env.Auctionator = { API = { v1 = {
    GetDisenchantPriceByItemLink = function() return 4000 end,
  } } }
  check("DE by link", ns.getDisenchantValue("item:de") == 4000)
  w.env.Auctionator.API.v1.GetDisenchantPriceByItemLink = function() error("boom") end
  check("broken DE guarded", ns.getDisenchantValue("item:de") == nil)
end

-- 61b. TSM auction falls back realm -> region -> history -> floor; a
-- broken source or conversion just yields no opinion.
do
  local w = newWorld()
  local ns = loadAddon(w)
  w.itemIDs["item:tsmfb"] = 778
  w.env.TSM_API = {
    ToItemString = function(input) return "i:" .. tostring(input) end,
    GetCustomPriceValue = function(src)
      if src == "DBMarket" then return nil end
      if src == "DBRegionMarketAvg" then return 2000 end
      return nil
    end,
  }
  check("tsm fallback to region", ns.getAuctionPrice("item:tsmfb") == 2000)
  check("tsm itemID-only", ns.getAuctionPrice(nil, 778) == 2000)
  w.env.TSM_API.GetCustomPriceValue = function(src)
    if src == "DBMarket" then error("boom") end
    if src == "DBHistorical" then return 1500 end
    return nil
  end
  check("tsm broken source falls through", ns.getAuctionPrice("item:tsmfb") == 1500)
  w.env.TSM_API.GetCustomPriceValue = function() return nil end
  check("tsm no data no opinion", ns.getAuctionPrice("item:tsmfb") == nil)
  w.env.TSM_API.ToItemString = function() return nil end
  check("tsm nil conversion guarded", ns.getAuctionPrice("item:tsmfb") == nil)
  w.env.TSM_API.ToItemString = function() error("boom") end
  check("tsm erroring conversion guarded", ns.getAuctionPrice("item:tsmfb") == nil)
end

-- 61c. TSM Destroy feeds the disenchant value after Auctionator; broken
-- TSM never breaks the lookup.
do
  local w = newWorld()
  local ns = loadAddon(w)
  w.itemIDs["item:tsmde"] = 889
  w.env.TSM_API = {
    ToItemString = function(input) return "i:" .. tostring(input) end,
    GetCustomPriceValue = function(src)
      if src == "Destroy" then return 4000 end
      return nil
    end,
  }
  check("tsm DE by Destroy", ns.getDisenchantValue("item:tsmde") == 4000)
  check("tsm DE itemID-only", ns.getDisenchantValue(nil, 889) == 4000)
  w.env.Auctionator = { API = { v1 = {
    GetDisenchantPriceByItemLink = function() return 5000 end,
  } } }
  check("auctionator DE preferred", ns.getDisenchantValue("item:tsmde") == 5000)
  w.env.Auctionator = nil
  w.env.TSM_API.GetCustomPriceValue = function() error("boom") end
  check("broken tsm DE guarded", ns.getDisenchantValue("item:tsmde") == nil)
end

-- 62. The vendor sale skips whatever the auction math favors, and says why.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  local seq = 9000
  local function stock(link, price)
    seq = seq + 1
    w.itemIDs[link] = seq
    w.slots[link] = "INVTYPE_HEAD"
    w.classIDs[link] = 4
    w.rarities[link] = 2
    w.levels[link] = 100
    w.prices[link] = price
    w.bindTypes[link] = 1
    w.bags[0] = w.bags[0] or {}
    w.bags[0][#w.bags[0] + 1] = link
    return 0, #w.bags[0]
  end
  local bagA, slotA = stock("item:aucwin", 1000)
  local bagB, slotB = stock("item:vendorwin", 1000)
  w.env.Auctionator = { API = { v1 = {
    GetAuctionPriceByItemID = function(_, id)
      if id == w.itemIDs["item:aucwin"] then return 5000 end
      return nil
    end,
  } } }
  local n, value, leftover = ns.sellOldGearItems({
    { link = "item:aucwin", bag = bagA, slot = slotA, price = 1000 },
    { link = "item:vendorwin", bag = bagB, slot = slotB, price = 1000 },
  })
  check("auction-better skipped", n == 1 and value == 1000)
  check("skip names the reason",
    #leftover == 1 and leftover[1].reason:find("auction worth more", 1, true) ~= nil)
  check("skip shows the net",
    leftover[1].reason:find("47s 50c net", 1, true) ~= nil)
  check("rest sold", #w.sold == 1)
end

-- 63. A disenchant net above vendor also holds the item back.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  w.itemIDs["item:dewin"] = 9201
  w.slots["item:dewin"] = "INVTYPE_HEAD"
  w.classIDs["item:dewin"] = 4
  w.rarities["item:dewin"] = 2
  w.levels["item:dewin"] = 100
  w.prices["item:dewin"] = 1000
  w.bindTypes["item:dewin"] = 1
  w.bags[0] = { "item:dewin" }
  w.env.Auctionator = { API = { v1 = {
    GetDisenchantPriceByItemID = function() return 5000 end,
  } } }
  local n, _, leftover = ns.sellOldGearItems({
    { link = "item:dewin", bag = 0, slot = 1, price = 1000 },
  })
  check("de-better skipped",
    n == 0 and #leftover == 1
    and leftover[1].reason:find("disenchant worth more", 1, true) ~= nil)
end

-- 64. compareAuction off sells everything the vendor buys, like before.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().compareAuction = false
  w.itemIDs["item:plain"] = 9301
  w.bags[0] = { "item:plain" }
  w.env.Auctionator = { API = { v1 = {
    GetAuctionPriceByItemID = function() return 50000 end,
  } } }
  local n, _, leftover = ns.sellOldGearItems({
    { link = "item:plain", bag = 0, slot = 1, price = 100 },
  })
  check("opt-out sells", n == 1 and #leftover == 0)
end

-- 65. Kept gear worth more on the auction gets a hint line.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  w.itemIDs["item:keephint"] = 9101
  w.env.Auctionator = { API = { v1 = {
    GetAuctionPriceByItemID = function() return 5000 end,
    GetDisenchantPriceByItemLink = function() return 1000 end,
  } } }
  local hints = ns.keptAuctionHints({ { link = "item:keephint" } })
  check("hint listed",
    #hints == 1 and hints[1]:find("47s 50c net on auction", 1, true) ~= nil)
  w.env.Auctionator.API.v1.GetDisenchantPriceByItemLink = function() return 9000 end
  check("de-better silent",
    #ns.keptAuctionHints({ { link = "item:keephint" } }) == 0)
  ns.opts().compareAuction = false
  check("opt-out silent",
    #ns.keptAuctionHints({ { link = "item:keephint" } }) == 0)
end

-- 66. Expansion checklist: checked expansions sell across types, the
-- ilvl gap does not apply; unchecked expansions keep like before.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().sellLegion = true
  w.equipped[1] = gear(w, { slot = "INVTYPE_HEAD", level = 400 })
  local legionGear = gear(w, { slot = "INVTYPE_HEAD", level = 395,
    rarity = 1, expansion = 6 })
  local legionMat = gear(w, { classID = 7, expansion = 6, price = 50 })
  local classicMat = gear(w, { classID = 7, expansion = 0, price = 50 })
  local unknown = gear(w, { classID = 7, expansion = 6, price = 50 })
  w.expansions[unknown] = nil
  local b1, s1 = putBag(w, legionGear)
  local b2, s2 = putBag(w, legionMat)
  putBag(w, classicMat)
  putBag(w, unknown)
  check("legion checked", ns.expansionChecked(6) == true)
  check("classic unchecked", ns.expansionChecked(0) == false)
  check("unknown id unchecked", ns.expansionChecked(99) == false)
  check("expansion helper reads the ID", ns.expansionID(legionGear) == 6)
  check("expansion helper nil when unknown", ns.expansionID(unknown) == nil)
  check("gap bypassed for checked gear",
    ns.isExpansionJunk(legionGear, b1, s1) == true)
  check("trade good sells", ns.isExpansionJunk(legionMat, b2, s2) == true)
  check("unchecked keeps", ns.isExpansionJunk(classicMat, 0, 3) == false)
  check("unknown keeps", ns.isExpansionJunk(unknown, 0, 4) == false)
  local junk = ns.collectJunk()
  check("checklist collected", #junk.expJunk == 2)
  w.frame.onEvent(nil, "MERCHANT_SHOW")
  check("checklist sold", #w.sold == 2)
  w.frame.onEvent(nil, "MERCHANT_CLOSED")
  check("combined line",
    w.printed[1] == "|cff66ccffVocVendor|r: sold 2 items for 10s 50c")
end

-- 67. Keep gates hold for checked expansions: transmog, equipment sets,
-- Pawn upgrades, and live quest items never sell.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().sellLegion = true
  w.equipped[1] = gear(w, { slot = "INVTYPE_HEAD", level = 400 })
  local app = gear(w, { level = 100, expansion = 6, price = 500 })
  w.cosmetic[w.itemIDs[app]] = true
  w.noTransmog[app] = true
  local ab, as = putBag(w, app)
  check("uncollected appearance keeps",
    ns.isExpansionJunk(app, ab, as) == false)
  w.noTransmog[app] = nil
  check("collected appearance sells",
    ns.isExpansionJunk(app, ab, as) == true)
  local live = gear(w, { classID = 12, expansion = 6, price = 300 })
  w.tipLines[live] = { live, "A Quest Still Open" }
  local lb, ls = putBag(w, live)
  check("live quest item keeps",
    ns.isExpansionJunk(live, lb, ls) == false)
end

-- 67b. Equipment sets and Pawn upgrades keep, even checked.
do
  local w = newWorld()
  w.withPawn = true
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().sellLegion = true
  w.equipped[1] = gear(w, { slot = "INVTYPE_HEAD", level = 400 })
  local setGear = gear(w, { level = 100, expansion = 6, price = 500 })
  local sb, ss = putBag(w, setGear)
  w.equipSets[sb .. ":" .. ss] = true
  check("set gear keeps", ns.isExpansionJunk(setGear, sb, ss) == false)
  local flagged = gear(w, { level = 100, expansion = 6, price = 500 })
  w.pawnUpgrades[flagged] = true
  local fb, fs = putBag(w, flagged)
  check("Pawn upgrade keeps",
    ns.isExpansionJunk(flagged, fb, fs) == false)
end

-- 68. Dead quest items: with a price they sell; without one they list
-- for confirmed delete. Live quest items keep. Turn-ins reset the set.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().sellLegion = true
  w.completedQuestIDs = { 44 }
  w.questTitles = { [44] = "The Dead Quest" }
  local priced = gear(w, { classID = 12, expansion = 6, price = 300 })
  w.tipLines[priced] = { priced, "The Dead Quest" }
  local free = gear(w, { classID = 12, expansion = 6, price = 0 })
  w.tipLines[free] = { free, "The Dead Quest" }
  local pb, ps = putBag(w, priced)
  local fb, fs = putBag(w, free)
  check("priced dead quest sells",
    ns.isExpansionJunk(priced, pb, ps) == true)
  check("dead quest detected", ns.isDeadQuestItem(free) == true)
  check("free dead quest not junk",
    ns.isExpansionJunk(free, fb, fs) == false)
  local dead = ns.collectDeadItems()
  check("free dead quest listed",
    #dead == 1 and dead[1].link == free
    and dead[1].reason == "quest complete")
  check("priced dead quest not listed",
    (function() for _, it in ipairs(dead) do
      if it.link == priced then return false end end
      return true end)())
  w.frame.onEvent(nil, "QUEST_TURNED_IN")
  check("turn-in clears the quest cache", ns.deadQuestTitles == nil)
end

-- 69. Artifact-power tokens list for delete; the row click confirms,
-- the accept deletes, failures report. Combat disarms the click.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().sellLegion = true
  w.repairCan = false
  local ap = gear(w, { classID = 0, expansion = 6, price = 0 })
  w.artifactPower[ap] = true
  local ab, as = putBag(w, ap)
  check("ap token not junk", ns.isExpansionJunk(ap, ab, as) == false)
  local dead = ns.collectDeadItems()
  check("ap token listed",
    #dead == 1 and dead[1].reason == "artifact power")
  w.frame.onEvent(nil, "MERCHANT_SHOW")
  check("delete list opened", ns.deadWindow:IsShown())
  check("one row for one dead item", #ns.deadRows == 1)
  ns.deadRows[1].scripts.OnClick(ns.deadRows[1])
  check("row click asks", #w.popups == 1
    and w.popups[1].which == "VOCVENDOR_DELETE_ITEM"
    and w.popups[1].data.link == ap)
  w.env.StaticPopupDialogs.VOCVENDOR_DELETE_ITEM.OnAccept(nil,
    w.popups[1].data)
  check("accept deletes the slot", w.removed[ab .. ":" .. as] == true)
  check("cursor cleared", w.cursor == nil)
  check("deletion announced",
    w.printed[#w.printed] == "|cff66ccffVocVendor|r: deleted " .. ap)
end

-- 69b. Failed delete reports and puts the item back; combat disarms.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().sellLegion = true
  w.deleteErrors = true
  local ap = gear(w, { classID = 0, expansion = 6, price = 0 })
  w.artifactPower[ap] = true
  putBag(w, ap)
  w.frame.onEvent(nil, "MERCHANT_SHOW")
  ns.deadRows[1].scripts.OnClick(ns.deadRows[1])
  w.env.StaticPopupDialogs.VOCVENDOR_DELETE_ITEM.OnAccept(nil,
    w.popups[1].data)
  check("failed delete reports",
    w.printed[#w.printed] == "|cff66ccffVocVendor|r: couldn't delete " .. ap)
  w.deleteErrors = false
  w.combat = true
  w.popups = {}
  ns.deadRows[1].scripts.OnClick(ns.deadRows[1])
  check("combat click asks nothing", #w.popups == 0)
  check("combat click says so",
    w.printed[#w.printed] == "|cff66ccffVocVendor|r: can't delete during combat")
end

-- 70. Slash and compartment open the delete list; chat covers a
-- windowless client.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().sellLegion = true
  local ap = gear(w, { classID = 0, expansion = 6, price = 0 })
  w.artifactPower[ap] = true
  putBag(w, ap)
  w.env.SlashCmdList.VOCVENDOR("destroy")
  check("slash opens the delete list", ns.deadWindow:IsShown())
  w.bags[0] = {}
  if ns.deadWindow:IsShown() then ns.deadWindow:Hide() end
  w.playedSounds = {}
  w.env.SlashCmdList.VOCVENDOR("destroy")
  check("empty destroy answers",
    w.printed[#w.printed] == "|cff66ccffVocVendor|r: nothing to delete")
  putBag(w, ap)
  local opened = nil
  w.env.Settings.OpenToCategory = function(id) opened = id end
  w.env.VocVendor_CompartmentClick("VocVendor", "LeftButton")
  check("compartment opens the delete list", ns.deadWindow:IsShown())
  check("compartment skips settings when dead items wait", opened == nil)
end

-- 70b. Without a window the dead report falls back to chat.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().sellLegion = true
  local ap = gear(w, { classID = 0, expansion = 6, price = 0 })
  w.artifactPower[ap] = true
  putBag(w, ap)
  w.env.UIParent = nil -- windowless client: no window can open
  w.env.SlashCmdList.VOCVENDOR("destroy")
  check("chat names the dead pile",
    w.printed[1] == "|cff66ccffVocVendor|r: dead items the vendor won't buy (1 item):")
  check("chat lists the link", w.printed[2] == "  " .. ap)
end

-- 71. Every setting carries a value-changed callback (FAMILY.md
-- "Settings"), and a definition change re-evaluates the merchant
-- button mid-visit.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  local have, want = 0, 0
  for _ in pairs(w.settingCallbacks) do have = have + 1 end
  for _ in pairs(w.settingsReg) do want = want + 1 end
  check("every setting has a callback", have == want and want > 0)
  w.equipped[1] = gear(w, { slot = "INVTYPE_HEAD", level = 400 })
  putBag(w, gear(w, { slot = "INVTYPE_HEAD", level = 300 }))
  w.junkCount = 0
  ns.hookJunkButton()
  ns.refreshJunkButton()
  check("no grays, no opt-in: button off", w.buttonEnabled == false)
  ns.opts().junkOldGear = true -- the panel writes the table live
  w.settingCallbacks["VocVendor_junkOldGear"]()
  check("callback re-enables the button", w.buttonEnabled == true)
end

-- 72. Compartment click no-ops in combat; hover clears before painting
-- so repeated hovers never stack lines.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  local opened = nil
  w.env.Settings.OpenToCategory = function(id) opened = id end
  w.combat = true
  w.env.VocVendor_CompartmentClick("VocVendor", "LeftButton")
  check("combat click opens nothing", opened == nil)
  check("combat click says nothing", #w.printed == 0)
  check("combat click opens no window", ns.deWindow == nil and ns.deadWindow == nil)
  w.combat = false
  local btn = {}
  w.env.VocVendor_CompartmentEnter("VocVendor", btn)
  w.env.VocVendor_CompartmentEnter("VocVendor", btn)
  check("hover never stacks lines", #w.gametip.lines == 2)
end

-- 73. Right-click always opens Settings, even while kept gear waits;
-- left still opens the disenchant list first.
do
  local w = newWorld()
  w.canDE = true
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().junkOldGear = true
  w.equipped[1] = gear(w, { slot = "INVTYPE_HEAD", level = 400 })
  putBag(w, gear(w, { slot = "INVTYPE_HEAD", level = 300, price = 1000 }))
  local opened = nil
  w.env.Settings.OpenToCategory = function(id) opened = id end
  w.env.VocVendor_CompartmentClick("VocVendor", "RightButton")
  check("right-click opens settings", opened ~= nil)
  check("right-click says nothing", #w.printed == 0)
  check("right-click opens no window", ns.deWindow == nil and ns.deadWindow == nil)
  w.env.VocVendor_CompartmentClick("VocVendor", "LeftButton")
  check("left opens the disenchant list",
    ns.deWindow ~= nil and ns.deWindow:IsShown())
end

-- 74. Categories never overlap: one buff slot per item, and anything
-- unrecognized or special never gets one.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  local SC = w.env.Enum.ItemConsumableSubclass
  local function cat(sub, desc)
    return ns.consumableCategory(use(w, { sub = sub, desc = desc }))
  end
  check("food buffs", cat(SC.Fooddrink,
    "use: well fed. increases strength by 100 for 1 hour.") == "food")
  check("drink mana", cat(SC.Fooddrink,
    "use: restores 50000 mana over 27 sec. must remain seated.") == "drink")
  check("plain bread", cat(SC.Fooddrink,
    "use: restores 30000 health over 27 sec. must remain seated.") == "food")
  check("flask", cat(SC.Flasksphials,
    "use: increases strength by 300 for 2 hours.") == "flask")
  check("battle elixir", cat(SC.Elixir,
    "use: increases attack power by 200 for 1 hour.") == "battle")
  check("guardian elixir", cat(SC.Elixir,
    "use: increases stamina by 250 and armor by 100 for 1 hour.") == "guardian")
  check("mixed elixir keeps", cat(SC.Elixir,
    "use: increases strength by 100 and armor by 100 for 1 hour.") == nil)
  check("healing potion", cat(SC.Potion,
    "use: restores 100000 health.") == "healpotion")
  check("mana potion", cat(SC.Potion,
    "use: restores 80000 mana.") == "manapotion")
  check("dual potion routes by number", cat(SC.Potion,
    "use: restores 40000 health and 60000 mana.") == "manapotion")
  check("rage potion", cat(SC.Potion,
    "use: restores 100 rage.") == "resource:rage")
  check("fire protection", cat(SC.Potion,
    "use: absorbs 50000 fire damage for 1 hour.") == "protection:fire")
  check("bandage", cat(SC.Bandage,
    "use: heals 80000 damage over 8 sec.") == "bandage")
  check("scroll", cat(SC.Scroll,
    "use: increases intellect by 50 for 30 min.") == "scroll")
  check("weapon oil", cat(SC.Itemenhancement,
    "use: grants +30 attack power for 1 hour.") == "weapon")
  check("augment rune", cat(SC.Draught,
    "use: increases primary stat by 1801 for 1 hour.") == "utility")
  check("invisibility never sells", cat(SC.Potion,
    "use: turns you invisible for 18 sec.") == nil)
  check("water breathing never sells", cat(SC.Potion,
    "use: allows water breathing for 10 min.") == nil)
  check("summon never sells", cat(SC.Potion,
    "use: summons a delicious picnic for 10 min.") == nil)
  check("unknown subclass never sells", cat(SC.Other,
    "use: does something mysterious for 1 hour.") == nil)
  check("device never sells", cat(SC.Device,
    "use: increases strength by 500 for 1 hour.") == nil)
  check("gear is no category",
    ns.consumableCategory(gear(w, {})) == nil)
end

-- 75. Power ranking is tiered: number, then item level, then spec fit,
-- and a stronger off-spec item still wins.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  local SC = w.env.Enum.ItemConsumableSubclass
  local weak = use(w, { sub = SC.Potion,
    desc = "use: restores 50000 health.", ilvl = 100 })
  local strong = use(w, { sub = SC.Potion,
    desc = "use: restores 100000 health.", ilvl = 50 })
  check("stronger number wins",
    ns.consumableBetter(ns.consumablePower(strong),
      ns.consumablePower(weak)) == true)
  check("level does not save the weaker",
    ns.consumableBetter(ns.consumablePower(weak),
      ns.consumablePower(strong)) == false)
  local lo = use(w, { sub = SC.Flasksphials,
    desc = "use: increases strength by 300.", ilvl = 100 })
  local hi = use(w, { sub = SC.Flasksphials,
    desc = "use: increases strength by 300.", ilvl = 120 })
  check("ilvl breaks number ties",
    ns.consumableBetter(ns.consumablePower(hi),
      ns.consumablePower(lo)) == true)
  w.unitStats = { [1] = 500, [2] = 100, [4] = 100 } -- strength main
  local str = use(w, { sub = SC.Flasksphials,
    desc = "use: increases strength by 300.", ilvl = 100 })
  local agi = use(w, { sub = SC.Flasksphials,
    desc = "use: increases agility by 300.", ilvl = 100 })
  check("spec fit breaks ilvl ties",
    ns.consumableBetter(ns.consumablePower(str),
      ns.consumablePower(agi)) == true)
  local offspec = use(w, { sub = SC.Flasksphials,
    desc = "use: increases agility by 900.", ilvl = 50 })
  check("stronger off-spec still wins",
    ns.consumableBetter(ns.consumablePower(offspec),
      ns.consumablePower(str)) == true)
  w.denySecrets = true -- the client refuses the read: no preference, no error
  check("secret stats read as no preference", ns.playerStatWord() == nil)
  w.denySecrets = false
  check("open stats read again", ns.playerStatWord() == "strength")
end

-- 76. The winner keeps one stack even when unusable; losers sell even
-- when usable; protected items sit out.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  w.unitStats = { [1] = 500, [2] = 100, [4] = 100 }
  local SC = w.env.Enum.ItemConsumableSubclass
  local weak = use(w, { sub = SC.Potion, price = 50, minLevel = 1,
    desc = "use: restores 20000 health." })
  local strong = use(w, { sub = SC.Potion, price = 200, minLevel = 70,
    desc = "use: restores 90000 health." })
  putStack(w, weak, 5)
  putStack(w, strong, 3)
  local sale = ns.collectConsumableSale()
  check("only the loser sells", #sale == 1 and sale[1].link == weak)
  check("winner kept despite level", sale[1].link ~= strong)
  -- Two winner stacks: only the overflow sells.
  local w2 = newWorld()
  local ns2 = loadAddon(w2)
  clientLoaded(w2)
  w2.unitStats = { [1] = 500, [2] = 100, [4] = 100 }
  local big = use(w2, { sub = SC.Potion, price = 10, max = 20,
    desc = "use: restores 90000 health." })
  local small = use(w2, { sub = SC.Potion, price = 10, max = 20,
    desc = "use: restores 20000 health." })
  putStack(w2, big, 20)
  putStack(w2, big, 20)
  putStack(w2, small, 1)
  local sale2 = ns2.collectConsumableSale()
  check("overflow and loser sell",
    #sale2 == 2 and sale2[1].link == big and sale2[2].link == small)
  -- Protected items never appear, and unprotecting returns them.
  ns2.toggleProtect(big)
  check("protected announced",
    w2.printed[#w2.printed] == "|cff66ccffVocVendor|r: protected: " .. big)
  local sale3 = ns2.collectConsumableSale()
  check("protected winner sits out, rest wins the pool",
    #sale3 == 0)
  ns2.toggleProtect(big)
  check("unprotect announced",
    w2.printed[#w2.printed] == "|cff66ccffVocVendor|r: no longer protected: " .. big)
  check("unprotected winner overflows again",
    #ns2.collectConsumableSale() == 2)
end

-- 77. Vendor behavior: confirm by default, auto with the toggle, and a
-- visit ends with at most one winner stack per category.
do
  local w = newWorld()
  loadAddon(w)
  clientLoaded(w)
  w.unitStats = { [1] = 500, [2] = 100, [4] = 100 }
  local SC = w.env.Enum.ItemConsumableSubclass
  local weak = use(w, { sub = SC.Potion, price = 50,
    desc = "use: restores 20000 health." })
  local strong = use(w, { sub = SC.Potion, price = 200,
    desc = "use: restores 90000 health." })
  putStack(w, weak, 2)
  putStack(w, strong, 1)
  w.frame.onEvent(nil, "MERCHANT_SHOW")
  check("confirm popup by default", #w.popups == 1
    and w.popups[1].which == "VOCVENDOR_SELL_CONSUMABLES")
  check("confirm lists the loser", w.popups[1].data.items[1].link == weak)
  check("nothing sold before Sell All", #w.sold == 0)
  w.env.StaticPopupDialogs["VOCVENDOR_SELL_CONSUMABLES"].OnAccept(
    nil, w.popups[1].data)
  check("Sell All sells the loser", #w.sold == 1)
  check("summary names the sale",
    w.printed[3] == "|cff66ccffVocVendor|r: sold losing consumables (2 items for 1s 0c):")
  -- Auto path: sells on open with a summary, no popup.
  local a = newWorld()
  local nsa = loadAddon(a)
  clientLoaded(a)
  a.unitStats = { [1] = 500, [2] = 100, [4] = 100 }
  local weakA = use(a, { sub = SC.Potion, price = 50,
    desc = "use: restores 20000 health." })
  local strongA = use(a, { sub = SC.Potion, price = 200,
    desc = "use: restores 90000 health." })
  putStack(a, weakA, 2)
  putStack(a, strongA, 1)
  nsa.opts().autoSellConsumables = true
  a.frame.onEvent(nil, "MERCHANT_SHOW")
  check("auto path needs no popup", #a.popups == 0)
  check("auto path sells", #a.sold == 1)
  check("auto path summarizes",
    a.printed[1] == "|cff66ccffVocVendor|r: sold losing consumables (2 items for 1s 0c):")
  a.frame.onEvent(nil, "MERCHANT_CLOSED")
  check("success check: one winner stack left",
    #nsa.collectConsumableSale() == 0)
  -- Master toggle off: the visit ignores consumables.
  local o = newWorld()
  local nso = loadAddon(o)
  clientLoaded(o)
  putStack(o, use(o, { sub = SC.Potion, price = 50,
    desc = "use: restores 20000 health." }), 1)
  nso.opts().sellConsumables = false
  o.frame.onEvent(nil, "MERCHANT_SHOW")
  check("master off sells nothing", #o.sold == 0 and #o.popups == 0)
  nso.opts().sellConsumables = true
  nso.refreshConsumablePopup()
  check("master on keeps no hide", #o.hiddenPopups == 0)
  nso.opts().sellConsumables = false
  nso.refreshConsumablePopup()
  check("master off withdraws the confirm", #o.hiddenPopups == 1
    and o.hiddenPopups[1].which == "VOCVENDOR_SELL_CONSUMABLES")
end

-- 77b. The Sell All confirm lists which consumables sell: one row
-- per distinct item in the dialog, capped with an overflow line.
do
  local w = newWorld()
  local ns = loadAddon(w)
  local sale = {}
  for i = 1, 12 do
    sale[#sale + 1] = { link = "item:loss" .. i, price = 10, count = 1 }
  end
  local text = ns.consumableDialogText(sale)
  check("dialog asks the question",
    text:find("Sell 12 losing consumables for 1s 20c?", 1, true) ~= nil)
  check("dialog lists the rows",
    text:find("  item:loss1 for 10c", 1, true) ~= nil
    and text:find("  item:loss10 for 10c", 1, true) ~= nil)
  check("dialog caps with overflow",
    text:find("item:loss11", 1, true) == nil
    and text:find("...and 2 more (full list in chat)", 1, true) ~= nil)
  ns.reportConsumables(sale)
  check("popup carries the items", #w.popups == 1
    and w.popups[1].data.items == sale)
  check("shown dialog lists the sale",
    w.env.StaticPopupDialogs["VOCVENDOR_SELL_CONSUMABLES"].text == text)
  local one = { { link = "item:only", price = 50, count = 3 } }
  ns.reportConsumables(one)
  check("single-item dialog asks through the confirm path",
    w.env.StaticPopupDialogs["VOCVENDOR_SELL_CONSUMABLES"].text ==
    ns.consumableDialogText(one)
    and w.env.StaticPopupDialogs["VOCVENDOR_SELL_CONSUMABLES"].text:find(
      "Sell 3 losing consumables for 1s 50c?", 1, true) ~= nil)
end

-- 78. Slash: /vv consume needs a vendor; /vv protect toggles and lists.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  local SC = w.env.Enum.ItemConsumableSubclass
  local weak = use(w, { sub = SC.Potion, price = 50,
    desc = "use: restores 20000 health." })
  local strong = use(w, { sub = SC.Potion, price = 200,
    desc = "use: restores 90000 health." })
  putStack(w, weak, 1)
  putStack(w, strong, 1)
  w.merchantOpen = false
  w.env.SlashCmdList.VOCVENDOR("consume")
  check("consume needs a vendor",
    w.printed[1] == "|cff66ccffVocVendor|r: open a vendor first")
  check("consume sells nothing outside", #w.sold == 0)
  w.merchantOpen = true
  w.env.SlashCmdList.VOCVENDOR("consume")
  check("consume confirms at the vendor", #w.popups == 1
    and w.popups[1].which == "VOCVENDOR_SELL_CONSUMABLES")
  w.env.SlashCmdList.VOCVENDOR("protect " .. weak)
  check("protect announces",
    w.printed[#w.printed] == "|cff66ccffVocVendor|r: protected: " .. weak)
  check("protected loser leaves the sale",
    #ns.collectConsumableSale() == 0)
  w.env.SlashCmdList.VOCVENDOR("protect")
  check("protect opens the keeps window",
    ns.keepWindow ~= nil and ns.keepWindow:IsShown()
    and #ns.keepRows == 1 and ns.keepRows[1].text.text == weak)
  w.env.SlashCmdList.VOCVENDOR("protect bogus")
  check("protect rejects garbage",
    w.printed[#w.printed] == "|cff66ccffVocVendor|r: couldn't find bogus (shift-click it, or give its name or itemID)")
end

-- 78b. Slash: /vv protect takes a comma-separated list (AutoGear-style);
-- a list only ever keeps, so repeats report instead of exposing.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  local a = gear(w, {})
  local b = gear(w, {})
  w.playedSounds = {}
  ns.toggleProtect(a .. ", " .. b)
  check("list protects both", ns.isProtected(a) and ns.isProtected(b))
  check("list announces first",
    w.printed[#w.printed - 1] == "|cff66ccffVocVendor|r: protected: " .. a)
  check("list announces second",
    w.printed[#w.printed] == "|cff66ccffVocVendor|r: protected: " .. b)
  check("list confirms once", #w.playedSounds == 1 and w.playedSounds[1] == 856)
  local n = #w.printed
  w.playedSounds = {}
  ns.toggleProtect(a .. "," .. b)
  check("repeat keeps both", ns.isProtected(a) and ns.isProtected(b))
  check("repeat reports instead of exposing",
    w.printed[#w.printed - 1] == "|cff66ccffVocVendor|r: already protected: " .. a
    and w.printed[#w.printed] == "|cff66ccffVocVendor|r: already protected: " .. b)
  check("repeat stays silent", #w.playedSounds == 0 and #w.printed == n + 2)
  ns.toggleProtect(a)
  check("single still unkeeps one", not ns.isProtected(a) and ns.isProtected(b))
  -- Numeric IDs split the same way.
  local c = gear(w, {})
  local d = gear(w, {})
  ns.toggleProtect(w.itemIDs[c] .. "," .. w.itemIDs[d])
  check("numeric list protects", ns.isProtected(c) and ns.isProtected(d))
  -- A comma inside a display name never splits the link.
  local full = "|cffffffff|Hitem:424242:0:0:0|h[Foo, Bar]|h|r"
  w.itemIDs[full] = 424242
  local e = gear(w, {})
  ns.toggleProtect(full .. ", " .. e)
  check("link comma stays intact", ns.isProtected(full) and ns.isProtected(e))
  -- One bad entry reports without blocking the good one.
  local f = gear(w, {})
  local m = #w.printed
  w.playedSounds = {}
  ns.toggleProtect(f .. ", bogus")
  check("mixed list keeps the good one", ns.isProtected(f))
  check("mixed list names the bad one",
    w.printed[#w.printed] == "|cff66ccffVocVendor|r: couldn't find bogus (shift-click it, or give its name or itemID)")
  check("mixed list still confirms", #w.playedSounds == 1 and m < #w.printed)
end

-- 78c. Keeps window: /vv protect opens it, the box keeps typed or
-- shift-clicked links, a row click unkeeps, and chat lists when the
-- window cannot open.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  local a = gear(w, {})
  local b = gear(w, {})
  ns.openKeeps()
  check("empty keeps opens", ns.keepWindow ~= nil and ns.keepWindow:IsShown())
  check("empty keeps announces nothing", #w.printed == 0)
  ns.keepBox:SetText(a .. ", " .. b)
  ns.keepBox.scripts.OnEnterPressed(ns.keepBox)
  check("box keeps the list", ns.isProtected(a) and ns.isProtected(b))
  check("box clears", ns.keepBox:GetText() == "")
  check("box lists rows", #ns.keepRows == 2
    and ns.keepRows[1].text.text ~= nil and ns.keepRows[2].text.text ~= nil)
  check("rows read the set", ns.keepRows[1].keepID ~= nil
    and ns.keepRows[2].keepID ~= nil
    and ns.isProtected(a) and ns.isProtected(b))
  local first, second = ns.keepRows[1], ns.keepRows[2]
  local firstShown, secondShown = first.keepShown, second.keepShown
  first.scripts.OnClick(first)
  check("row click unkeeps",
    not ns.isProtected(firstShown) and ns.isProtected(secondShown))
  check("row click announces",
    w.printed[#w.printed] == "|cff66ccffVocVendor|r: no longer protected: " .. firstShown)
  check("row click confirms off", w.playedSounds[#w.playedSounds] == 857)
  ns.keepRows[2].scripts.OnClick(ns.keepRows[2])
  check("last row empties the set", not ns.isProtected(secondShown))
  check("unkeep unknown stays silent", (function()
    local n = #w.printed
    ns.unkeep(424242, "item:424242")
    return #w.printed == n
  end)())
  -- Window-less clients fall back to the chat list.
  local v = newWorld()
  local nsv = loadAddon(v)
  clientLoaded(v)
  local g = gear(v, {})
  nsv.toggleProtect(g)
  v.printed = {}
  v.env.CreateFrame = nil
  nsv.keepWindow = nil
  v.env.SlashCmdList.VOCVENDOR("protect")
  check("fallback lists", v.printed[#v.printed] == "  " .. g)
end

-- 78d. Shift-click reception: the keeps box hooks Blizzard's own
-- link funnel and keeps the link only while focused and shown.
do
  local w = newWorld()
  local ns = loadAddon(w)
  w.env.ChatFrameUtil = { InsertLink = function() return false end }
  clientLoaded(w)
  ns.openKeeps()
  local hooked = w.hooks[w.env.ChatFrameUtil]
    and w.hooks[w.env.ChatFrameUtil].InsertLink
  check("link funnel hooked", type(hooked) == "function")
  local a = gear(w, {})
  local n = #w.printed
  hooked(a) -- box not focused: passes through untouched
  check("unfocused shift-click ignored",
    not ns.isProtected(a) and #w.printed == n)
  ns.keepBox.scripts.OnEditFocusGained(ns.keepBox)
  hooked(a)
  check("focused shift-click keeps", ns.isProtected(a))
  check("focused shift-click lists", #ns.keepRows == 1
    and ns.keepRows[1].text.text == a)
  local m = #w.printed
  hooked("spell:1126") -- not an item: ignored, never announced
  check("non-item shift-click ignored", #w.printed == m)
  ns.keepBox.scripts.OnEditFocusLost(ns.keepBox)
  local b = gear(w, {})
  hooked(b)
  check("defocused shift-click ignored", not ns.isProtected(b))
  ns.keepWindow:Hide()
  ns.keepBox.scripts.OnEditFocusGained(ns.keepBox)
  hooked(b)
  check("hidden window ignores shift-click", not ns.isProtected(b))
  -- Without the funnel the hook never installs, typed entry works.
  local u = newWorld()
  local nsu = loadAddon(u)
  clientLoaded(u)
  nsu.openKeeps()
  local found = false
  for _, fns in pairs(u.hooks) do
    if type(fns) == "table" and fns.InsertLink then found = true end
  end
  check("no funnel means no hook", found == false)
  local c = gear(u, {})
  nsu.keepBox:SetText(c)
  nsu.keepBox.scripts.OnEnterPressed(nsu.keepBox)
  check("typed entry works unhooked", nsu.isProtected(c))
end

-- 78e. Keeps hold on every path: bare names keep, and protection
-- covers old gear, expansion junk, dead items, late protects, and
-- grays (which skip Blizzard's bulk sale while any is kept).
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  -- Bare names keep what's in the bags (case-insensitive).
  w.itemIDs["Sword of Dawn"] = 777001
  w.bags[0] = { "Sword of Dawn" }
  ns.toggleProtect("sword of dawn")
  check("name keeps by ID", ns.isProtected("Sword of Dawn"))
  check("name announces the link",
    w.printed[#w.printed] == "|cff66ccffVocVendor|r: protected: Sword of Dawn")
  local n = #w.printed
  ns.toggleProtect("Sword of Dawn")
  check("naming a kept item reports",
    w.printed[#w.printed] == "|cff66ccffVocVendor|r: already protected: Sword of Dawn"
    and #w.printed == n + 1)
  ns.toggleProtect("no such blade")
  check("unknown name errors",
    w.printed[#w.printed] == "|cff66ccffVocVendor|r: couldn't find no such blade (shift-click it, or give its name or itemID)")
  -- Old gear: protected pieces never collect, and a late protect
  -- holds at the click.
  ns.opts().junkOldGear = true
  w.equipped[1] = gear(w, { slot = "INVTYPE_HEAD", level = 400 })
  local old = gear(w, { slot = "INVTYPE_HEAD", level = 300, price = 1000 })
  putBag(w, old)
  local found = false
  for _, it in ipairs(ns.collectOldGear()) do
    if it.link == old then found = true end
  end
  check("old gear collects unprotected", found == true)
  local why = {}
  ns.toggleProtect(old)
  check("old gear explains the keep",
    ns.isOldGear(old, 30, nil, nil, why) == false
    and why.reason == "kept (/vv protect)")
  check("old gear excludes the kept", #ns.collectOldGear() == 0)
  local sb, ss = putBag(w, gear(w, { slot = "INVTYPE_HEAD", level = 300, price = 1000 }))
  local late = w.bags[0][ss]
  local items = ns.collectOldGear()
  check("late candidate collects", #items == 1)
  ns.toggleProtect(late)
  local ln, _, left = ns.sellOldGearItems(items)
  check("late protect holds at the click",
    ln == 0 and #left == 1 and left[1].reason == "protected")
  check("late protect leaves the item",
    w.removed[sb .. ":" .. ss] ~= true)
  -- Expansion junk and dead items honor the keep too.
  ns.opts().sellTww = true
  local exp = gear(w, { slot = "", classID = 7, expansion = 10, price = 500, rarity = 1 })
  putBag(w, exp)
  check("expansion junk collects unprotected",
    ns.isExpansionJunk(exp, 0, #w.bags[0]) == true)
  ns.toggleProtect(exp)
  check("expansion junk excludes the kept",
    ns.isExpansionJunk(exp, 0, #w.bags[0]) == false)
  ns.opts().sellLegion = true
  local ap = gear(w, { classID = 0, expansion = 6, price = 0 })
  w.artifactPower[ap] = true
  local ab, as = putBag(w, ap)
  check("dead item collects unprotected",
    ns.deadReason(ap, ab, as) == "artifact power")
  ns.toggleProtect(ap)
  check("dead item excludes the kept", ns.deadReason(ap, ab, as) == nil)
  local dead = false
  for _, it in ipairs(ns.collectDeadItems()) do
    if it.link == ap then dead = true end
  end
  check("dead list excludes the kept", dead == false)
  -- Grays: bulk while nothing is kept, per-item clicks while any is.
  local g = newWorld()
  local nsg = loadAddon(g)
  clientLoaded(g)
  g.junkCount = 2
  g.junkValue = 300
  local g1 = gear(g, { slot = "", classID = 7, rarity = 0, price = 100 })
  local g2 = gear(g, { slot = "", classID = 7, rarity = 0, price = 200 })
  putBag(g, g1)
  putBag(g, g2)
  local earned, sold = nsg.sellGrays()
  check("bulk sells unkept grays", g.junkSold == true and earned == 300 and sold == 2)
  local h = newWorld()
  local nsh = loadAddon(h)
  clientLoaded(h)
  h.junkCount = 2
  local h1 = gear(h, { slot = "", classID = 7, rarity = 0, price = 100 })
  local h2 = gear(h, { slot = "", classID = 7, rarity = 0, price = 200 })
  local hb1, hs1 = putBag(h, h1)
  putBag(h, h2)
  nsh.toggleProtect(h1)
  local hearned, hsold = nsh.sellGrays()
  check("kept gray survives", h.removed[hb1 .. ":" .. hs1] ~= true)
  check("other grays still sell", hsold == 1 and h.junkSold == false)
  check("bulk never runs with keeps", hearned == 0)
  -- Nothing sellable left: the button explains instead of clicking.
  local k = newWorld()
  local nsk = loadAddon(k)
  clientLoaded(k)
  k.junkCount = 2
  local k1 = gear(k, { slot = "", classID = 7, rarity = 0, price = 100 })
  local k2 = gear(k, { slot = "", classID = 7, rarity = 0, price = 200 })
  local kb1, ks1 = putBag(k, k1)
  local kb2, ks2 = putBag(k, k2)
  nsk.toggleProtect(k1)
  nsk.toggleProtect(k2)
  local kearned, ksold = nsk.sellGrays()
  check("all-kept grays sell nothing", ksold == 0 and kearned == 0)
  check("all-kept grays survive",
    k.removed[kb1 .. ":" .. ks1] ~= true
    and k.removed[kb2 .. ":" .. ks2] ~= true)
  k.frame.onEvent(nil, "MERCHANT_SHOW")
  k.env.SlashCmdList.VOCVENDOR("")
  check("all-kept grays explain", k.printed[#k.printed] == "|cff66ccffVocVendor|r: kept 2 gray")
  check("all-kept grays skip the bulk click", k.blizzClicked == false)
end

-- 79. Never-sell guards hold end to end: quest, unrecognized, special,
-- uncached, and unsellable items never reach the sale.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  local SC = w.env.Enum.ItemConsumableSubclass
  local quest = use(w, { sub = SC.Potion, price = 50,
    desc = "use: restores 99999 health." })
  w.classIDs[quest] = 12 -- quest item: keeps unless proven dead
  local strange = use(w, { sub = SC.Other, price = 50,
    desc = "use: does something mysterious." })
  local invis = use(w, { sub = SC.Potion, price = 50,
    desc = "use: turns you invisible for 18 sec." })
  local uncached = use(w, { sub = SC.Potion, price = 50,
    desc = "use: restores 88888 health." })
  w.uncached[uncached] = true
  local worthless = use(w, { sub = SC.Potion, price = 0,
    desc = "use: restores 77777 health." })
  local nosuch = use(w, { sub = SC.Potion, price = 50, noSpell = true,
    desc = "use: restores 66666 health." })
  putStack(w, quest, 1)
  putStack(w, strange, 1)
  putStack(w, invis, 1)
  putStack(w, uncached, 1)
  putStack(w, worthless, 1)
  putStack(w, nosuch, 1)
  local sale = ns.collectConsumableSale()
  check("nothing unguarded sells", #sale == 0)
end

-- 80. New-API gaps degrade to keep, never error, and one scan reads
-- each spell description once.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  local SC = w.env.Enum.ItemConsumableSubclass
  local flask = use(w, { sub = SC.Flasksphials, price = 50,
    desc = "use: increases strength by 300." })
  putStack(w, flask, 1)
  local spellFn = w.env.C_Item.GetItemSpell
  w.env.C_Item.GetItemSpell = nil -- client without the lookup
  check("no spell API keeps", #ns.collectConsumableSale() == 0
    and ns.consumableCategory(flask) == "flask" -- placed, but unranked
    and ns.consumablePower(flask) == nil)
  w.env.C_Item.GetItemSpell = spellFn
  local descFn = w.env.C_Spell.GetSpellDescription
  w.env.C_Spell.GetSpellDescription = nil -- data not loaded yet
  check("no description keeps", #ns.collectConsumableSale() == 0)
  w.env.C_Spell.GetSpellDescription = descFn
  w.env.UnitStat = nil -- client without the tiebreak stat
  check("no stat API reads no preference", ns.playerStatWord() == nil)
  check("ranking still works without it",
    ns.consumableBetter(ns.consumablePower(flask),
      { num = 1, ilvl = 0, id = 0, desc = "" }) == true)
  w.env.UnitStat = function(_, i) return (w.unitStats or {})[i] end
  w.env.canaccessvalue = nil -- older client: everything accessible
  w.unitStats = { [1] = 500, [2] = 100, [4] = 100 }
  check("no secret API still tiebreaks",
    ns.playerStatWord() == "strength")
  -- One flask across three slots, one scan: one description read.
  local w2 = newWorld()
  local ns2 = loadAddon(w2)
  clientLoaded(w2)
  local one = use(w2, { sub = SC.Flasksphials, price = 50, max = 20,
    desc = "use: increases strength by 300." })
  for i = 1, 3 do putStack(w2, one, 1) end
  local calls = 0
  local baseDesc = w2.env.C_Spell.GetSpellDescription
  w2.env.C_Spell.GetSpellDescription = function(id)
    calls = calls + 1
    return baseDesc(id)
  end
  check("one stack kept across slots", #ns2.collectConsumableSale() == 0)
  check("description read once per link", calls == 1)
end

-- 81. Profession tools are never old gear, and the expansion sweep
-- never touches confidently placed consumables.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().junkOldGear = true
  w.unitStats = { [1] = 500, [2] = 100, [4] = 100 }
  local WSC = w.env.Enum.ItemWeaponSubclass
  local SC = w.env.Enum.ItemConsumableSubclass
  -- A fishing pole far below the equipped weapon: a tool, not junk.
  w.equipped[16] = gear(w, { slot = "INVTYPE_2HWEAPON", classID = 2, level = 400 })
  local pole = gear(w, { slot = "INVTYPE_2HWEAPON", classID = 2,
    sub = WSC.Fishingpole, level = 10, price = 100 })
  putBag(w, pole)
  check("fishing pole is never old gear", ns.isOldGear(pole, 30) == false)
  check("pole excluded from the sale", #ns.collectOldGear() == 0)
  -- A real old weapon alongside still sells.
  local rusty = gear(w, { slot = "INVTYPE_2HWEAPON", classID = 2, sub = 8,
    level = 300, price = 100 })
  putBag(w, rusty)
  check("real old weapon still sells",
    #ns.collectOldGear() == 1 and ns.collectOldGear()[1].link == rusty)
  -- Classic checked: categorized food defers to the consumable sale,
  -- uncategorized trade goods still sweep.
  ns.opts().sellClassic = true
  local weak = use(w, { sub = SC.Potion, price = 50, expansion = 0,
    desc = "use: restores 20000 health." })
  local strong = use(w, { sub = SC.Potion, price = 200, expansion = 0,
    desc = "use: restores 90000 health." })
  local pearls = use(w, { class = 7, sub = 0, price = 60, expansion = 0,
    desc = "no use effect at all." })
  putStack(w, weak, 2)
  putStack(w, strong, 1)
  putStack(w, pearls, 3)
  local exp = ns.collectExpansionJunk()
  check("expansion sweep spares categorized food",
    #exp == 1 and exp[1].link == pearls)
  local sale = ns.collectConsumableSale()
  check("consumable sale still takes the loser",
    #sale == 1 and sale[1].link == weak)
end

-- 81b. Profession tools never sell, whatever the sweep: a Classic
-- skinning knife (Weapon/Generic in a weapon slot, Forever ID 7005),
-- a legacy Miscellaneous implement, a Profession-class tool, and a
-- fishing pole all keep when their expansion is checked. The click
-- guards hold them too, so a stale list reports "profession tool"
-- instead of a misleading auction verdict.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().junkOldGear = true
  ns.opts().sellClassic = true
  ns.opts().sellVendorWins = true
  w.equipped[16] = gear(w, { slot = "INVTYPE_2HWEAPON", classID = 2, level = 400 })
  local WSC = w.env.Enum.ItemWeaponSubclass
  local knife = gear(w, { slot = "INVTYPE_WEAPON", classID = 2, sub = WSC.Generic,
    level = 4, price = 16, expansion = 0 })
  local legacy = gear(w, { slot = "INVTYPE_WEAPON", classID = 15, sub = 4,
    level = 4, price = 16, expansion = 0 })
  local pick = gear(w, { slot = "INVTYPE_PROFESSION_TOOL", classID = 19, sub = 10,
    level = 1, price = 100, expansion = 0 })
  local pole = gear(w, { slot = "INVTYPE_2HWEAPON", classID = 2,
    sub = WSC.Fishingpole, level = 10, price = 100, expansion = 0 })
  local real = gear(w, { slot = "INVTYPE_2HWEAPON", classID = 2, sub = 7,
    level = 300, price = 100, expansion = 0 })
  local bKnife, sKnife = putBag(w, knife)
  local bLegacy, sLegacy = putBag(w, legacy)
  local bPick, sPick = putBag(w, pick)
  local bPole, sPole = putBag(w, pole)
  local _, _ = putBag(w, real)
  check("skinning knife is a profession tool", ns.isProfessionTool(knife) == true)
  check("legacy misc implement is a profession tool", ns.isProfessionTool(legacy) == true)
  check("profession-class tool is a profession tool", ns.isProfessionTool(pick) == true)
  check("fishing pole is a profession tool", ns.isProfessionTool(pole) == true)
  check("real weapon is not a profession tool", ns.isProfessionTool(real) == false)
  check("knife never old gear", ns.isOldGear(knife, 30) == false)
  check("pole never old gear", ns.isOldGear(pole, 30) == false)
  check("real weapon still old gear", ns.isOldGear(real, 30) == true)
  check("knife never expansion junk",
    ns.isExpansionJunk(knife, bKnife, sKnife) == false)
  check("legacy never expansion junk",
    ns.isExpansionJunk(legacy, bLegacy, sLegacy) == false)
  check("profession tool never expansion junk",
    ns.isExpansionJunk(pick, bPick, sPick) == false)
  check("pole never expansion junk",
    ns.isExpansionJunk(pole, bPole, sPole) == false)
  check("tools excluded from the old-gear sweep", #ns.collectOldGear() == 1)
  check("tools excluded from the expansion sweep", #ns.collectExpansionJunk() == 1)
  w.merchantOpen = true
  w.env.Auctionator = { API = { v1 = {
    GetAuctionPriceByItemID = function(_, _) return 99 end,
  } } }
  check("knife never vendor wins",
    ns.isVendorWins(knife, bKnife, sKnife) == false)
  check("real weapon still vendor wins",
    ns.isVendorWins(real, 0, 5) == true)
  -- Click-time guard: a tool on a stale candidate list holds with its
  -- own reason, never a net-profit verdict (vendor 16c vs 94c net).
  local n, _, leftover = ns.sellOldGearItems({ { link = knife, bag = bKnife,
    slot = sKnife, price = 16 } })
  check("stale tool never sells on the old-gear click", n == 0 and #w.sold == 0)
  check("stale tool reports its own reason",
    #leftover == 1 and leftover[1].reason == "profession tool")
end

-- 82. Sale guards and diagnosis: a closed vendor stops cleanly, taint
-- blocks announce, realistic descriptions still rank, /vv diag reports.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  local SC = w.env.Enum.ItemConsumableSubclass
  local weak = use(w, { sub = SC.Potion, price = 50, expansion = 0,
    desc = "use: restores 66 health over 6 sec. requires level 1." })
  local strong = use(w, { sub = SC.Potion, price = 200, expansion = 0,
    desc = "use: restores 161 health over 7 sec. requires level 5." })
  putStack(w, weak, 1)
  putStack(w, strong, 1)
  check("noise does not invert ranks",
    ns.consumableBetter(ns.consumablePower(strong),
      ns.consumablePower(weak)) == true)
  -- Closed vendor: nothing attempted, everything explained.
  w.merchantOpen = false
  local sale = ns.collectConsumableSale()
  check("closed vendor still collects", #sale == 1)
  local n, _, leftover = ns.sellConsumableItems(sale)
  check("closed vendor sells nothing", n == 0 and #w.sold == 0)
  check("closed vendor says so", leftover[1].reason == "vendor closed")
  w.merchantOpen = true
  -- Taint blocks name the function; strangers stay silent.
  local before = #w.printed
  w.frame.onEvent(nil, "ADDON_ACTION_BLOCKED", "SomeOther", "UseContainerItem")
  check("stranger blocks stay silent", #w.printed == before)
  w.frame.onEvent(nil, "ADDON_ACTION_BLOCKED", "VocVendor", "UseContainerItem")
  check("own block announces",
    w.printed[#w.printed] == "|cff66ccffVocVendor|r: the client blocked UseContainerItem (sale click refused; nothing sold - /reload and try once more)")
  check("block recorded", ns.lastBlock == "UseContainerItem")
  -- Diag reports the winner with its numbers and the sale rows.
  w.env.SlashCmdList.VOCVENDOR("diag")
  check("diag announces",
    w.printed[#w.printed - 3] == "|cff66ccffVocVendor|r: consumable ranks:")
  check("diag names the winner and its numbers",
    w.printed[#w.printed - 2]:find("wins (161, ilvl 100)", 1, true) ~= nil)
  check("diag lists the sale row",
    w.printed[#w.printed - 1] == "    " .. weak .. " x1")
  check("diag repeats the block",
    w.printed[#w.printed] == "  blocked earlier: UseContainerItem")
end

-- 83. AutoGear guest: the upgrade veto always holds, and its score
-- outranks raw ilvl wherever it rates both ends.
do
  local w = newWorld()
  w.withAutoGear = true
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().junkOldGear = true
  w.equipped[16] = gear(w, { slot = "INVTYPE_2HWEAPON", classID = 2, level = 400 })
  -- Higher guest score beats a higher item level: never an upgrade sale.
  local better = gear(w, { slot = "INVTYPE_2HWEAPON", classID = 2,
    level = 300, price = 100 })
  w.gearScores[better] = 500
  w.gearScores[w.equipped[16]] = 100
  putBag(w, better)
  check("guest upgrade never sells", ns.isOldGear(better, 30) == false)
  check("veto holds in the sweep", #ns.collectOldGear() == 0)
  -- No item levels at all: the score ranks strictly, like a gap of 1.
  -- (No cushion: while questing, replacements land a few points below
  -- equipped, and a cushion keeps every one of them.)
  w.levels[better] = nil -- client gives no item level for the candidate
  w.gearScores[better] = 50
  w.gearScores[w.equipped[16]] = 100
  check("score fallback sells the clearly worse",
    ns.isOldGear(better, 30) == true)
  check("fallback reaches the sweep",
    #ns.collectOldGear() == 1 and ns.collectOldGear()[1].link == better)
  w.gearScores[better] = 95
  check("score slightly worse sells",
    ns.isOldGear(better, 30) == true)
  w.gearScores[better] = 100
  check("score tie keeps", ns.isOldGear(better, 30) == false)
  -- No score and no ilvl: unknown keeps.
  w.gearScores[better] = nil
  check("no metric keeps", ns.isOldGear(better, 30) == false)
end

-- 84. Children gate on their parents and sections head the panel.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  local gateOf = {}
  for _, g in ipairs(w.gated) do gateOf[g.child.key] = g end
  check("gap gated under junk", gateOf.oldGearIlvlGap
    and gateOf.oldGearIlvlGap.parent.key == "junkOldGear")
  check("BoE gated under junk", gateOf.oldGearBoE
    and gateOf.oldGearBoE.parent.key == "junkOldGear")
  check("Warbound gated under junk", gateOf.oldGearWarbound
    and gateOf.oldGearWarbound.parent.key == "junkOldGear")
  check("auto consumables gated", gateOf.autoSellConsumables
    and gateOf.autoSellConsumables.parent.key == "sellConsumables")
  check("guild repair gated", gateOf.guildRepair
    and gateOf.guildRepair.parent.key == "autoRepair")
  check("five gated children", #w.gated == 5)
  ns.opts().junkOldGear = false
  check("predicate follows the parent off", gateOf.oldGearIlvlGap.pred() == false)
  ns.opts().junkOldGear = true
  check("predicate follows the parent on", gateOf.oldGearIlvlGap.pred() == true)
  check("five headers", #w.settingsHeaders == 5)
  check("selling heads the panel", w.settingsHeaders[1].header == "Selling")
  check("using groups the macros", w.settingsHeaders[2].header == "Using")
  check("repair sectioned", w.settingsHeaders[3].header == "Repair")
  check("announcements sectioned", w.settingsHeaders[4].header == "Announcements")
  check("expansions sectioned", w.settingsHeaders[5].header == "Expansions")
end

-- 85. Onboarding: a returning player auto-enables safe settings with one
-- chat line each and a New tag; sale-expanding keys stay off silently.
do
  local w = newWorld()
  w.savedVars = { autoSell = false } -- an old DB missing newer keys
  local ns = loadAddon(w)
  w.env.GetServerTime = function() return 2000000 end
  clientLoaded(w)
  local o = ns.opts()
  check("safe setting auto-on", o.keepDisenchantable == true)
  check("compare auto-on", o.compareAuction == true)
  check("denied setting stays off", o.junkOldGear == false)
  check("denied expansion stays off", o.sellLegion == false)
  check("use macros stay off", o.useMacros == false)
  local announced = {}
  for _, line in ipairs(w.printed) do announced[line] = true end
  check("announced once per setting", #w.printed == 7
    and announced["|cff66ccffVocVendor|r: new setting on: autoRepair"]
    and announced["|cff66ccffVocVendor|r: new setting on: guildRepair"]
    and announced["|cff66ccffVocVendor|r: new setting on: announce"]
    and announced["|cff66ccffVocVendor|r: new setting on: keepDisenchantable"]
    and announced["|cff66ccffVocVendor|r: new setting on: compareAuction"]
    and announced["|cff66ccffVocVendor|r: new setting on: fillAmmo"]
    and announced["|cff66ccffVocVendor|r: new setting on: sellConsumables"])
  check("denied setting untagged", ns.db.newSeen.junkOldGear == nil)
  check("fresh tag visible", ns.isNew("keepDisenchantable", 2000000) == true)
  check("tag expires after the horizon",
    ns.isNew("keepDisenchantable", 2000000 + 8 * 24 * 60 * 60) == false)
end

-- 86. Fresh installs fill silently; a missing clock still enables, tagless.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts()
  check("fresh install silent", #w.printed == 0)
  check("fresh install untagged", next(ns.db.newSeen) == nil)
  local old = newWorld()
  old.savedVars = { autoSell = false }
  local nso = loadAddon(old)
  clientLoaded(old) -- no GetServerTime: the client cannot say
  check("clockless auto-on", nso.opts().keepDisenchantable == true)
  check("clockless tagless", nso.isNew("keepDisenchantable", 2000000) == false)
end

-- 87. New tags label the panel and dismiss-new clears them at once.
do
  local w = newWorld()
  w.savedVars = { autoSell = true }
  local ns = loadAddon(w)
  w.env.GetServerTime = function() return 2000000 end
  clientLoaded(w) -- onboarding stamps inside the panel build
  check("new setting tagged",
    w.settingsReg["VocVendor_keepDisenchantable"].label:find("(New)", 1, true) ~= nil)
  check("denied setting untagged",
    w.settingsReg["VocVendor_junkOldGear"].label:find("New", 1, true) == nil)
  w.env.SlashCmdList.VOCVENDOR("dismiss-new")
  check("dismiss clears every tag", next(ns.db.newSeen) == nil)
  check("dismiss confirms",
    w.printed[#w.printed] == "|cff66ccffVocVendor|r: new tags cleared")
  w.env.SlashCmdList.VOCVENDOR("dismiss-new")
  check("empty dismiss stays silent",
    w.printed[#w.printed] == "|cff66ccffVocVendor|r: new tags cleared")
end

-- 88. Readouts and toggles confirm with sound; nothing-lines stay silent.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  local link = gear(w, { slot = "INVTYPE_HEAD", level = 100 })
  ns.toggleProtect(link)
  check("protect confirms on", w.playedSounds[1] == 856)
  ns.toggleProtect(link)
  check("unprotect confirms off", w.playedSounds[2] == 857)
  w.playedSounds = {}
  ns.listProtected()
  check("empty list stays silent",
    #w.playedSounds == 0
    and w.printed[#w.printed] == "|cff66ccffVocVendor|r: nothing protected")
  ns.toggleProtect(link)
  w.playedSounds = {}
  ns.listProtected()
  check("list confirms open", w.playedSounds[1] == 850)
  w.playedSounds = {}
  ns.openConfig()
  check("config confirms open", w.playedSounds[1] == 850)
  -- Kept fallback: windowless clients read out over chat, with sound.
  local n = newWorld()
  n.canDE = true
  n.repairCan = false
  n.noSecure = true
  local nsn = loadAddon(n)
  clientLoaded(n)
  nsn.opts().junkOldGear = true
  n.equipped[1] = gear(n, { slot = "INVTYPE_HEAD", level = 400 })
  putBag(n, gear(n, { slot = "INVTYPE_HEAD", level = 300, price = 1000 }))
  n.frame.onEvent(nil, "MERCHANT_SHOW")
  check("kept fallback confirms open", n.playedSounds[1] == 850)
  -- Dead fallback over chat confirms the same way.
  local d = newWorld()
  local nsd = loadAddon(d)
  clientLoaded(d)
  nsd.opts().sellLegion = true
  local ap = gear(d, { classID = 0, expansion = 6, price = 0 })
  d.artifactPower[ap] = true
  putBag(d, ap)
  d.env.UIParent = nil
  d.playedSounds = {}
  d.env.SlashCmdList.VOCVENDOR("destroy")
  check("dead fallback confirms open", d.playedSounds[1] == 850)
  -- The consumable confirm list confirms as it opens.
  local c = newWorld()
  loadAddon(c)
  clientLoaded(c)
  c.unitStats = { [1] = 500, [2] = 100, [4] = 100 }
  local SC = c.env.Enum.ItemConsumableSubclass
  putStack(c, use(c, { sub = SC.Potion, price = 50,
    desc = "use: restores 20000 health." }), 2)
  putStack(c, use(c, { sub = SC.Potion, price = 200,
    desc = "use: restores 90000 health." }), 1)
  c.playedSounds = {}
  c.frame.onEvent(nil, "MERCHANT_SHOW")
  check("confirm list confirms open", c.playedSounds[1] == 850)
end

-- 89. Row tooltips name the action in white and warn red in combat.
do
  local w = newWorld()
  w.canDE = true
  w.repairCan = false
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().junkOldGear = true
  w.equipped[1] = gear(w, { slot = "INVTYPE_HEAD", level = 400 })
  putBag(w, gear(w, { slot = "INVTYPE_HEAD", level = 300, price = 1000 }))
  w.frame.onEvent(nil, "MERCHANT_SHOW")
  local row = ns.deRows[1]
  w.gametip.lines = {}
  w.gametip.colors = {}
  row.scripts.OnEnter(row)
  check("disenchant action in white", w.gametip.lines[1] == "Click to disenchant"
    and w.gametip.colors[1][1] == 1 and w.gametip.colors[1][2] == 1)
  check("no restriction outside combat", #w.gametip.lines == 1)
  w.combat = true
  w.gametip.lines = {}
  w.gametip.colors = {}
  row.scripts.OnEnter(row)
  check("combat restriction in red", w.gametip.lines[2] == "Does not work in combat"
    and w.gametip.colors[2][1] == 0.9)
  check("drag never tooltips", (function()
    w.env.IsMouseButtonDown = function() return true end
    w.gametip.lines = {}
    row.scripts.OnEnter(row)
    w.env.IsMouseButtonDown = function() return false end
    return #w.gametip.lines == 0
  end)())
  -- The delete row follows the same contract.
  local d = newWorld()
  local nsd = loadAddon(d)
  clientLoaded(d)
  nsd.opts().sellLegion = true
  local ap = gear(d, { classID = 0, expansion = 6, price = 0 })
  d.artifactPower[ap] = true
  putBag(d, ap)
  d.env.SlashCmdList.VOCVENDOR("destroy")
  local drow = nsd.deadRows[1]
  d.gametip.lines = {}
  d.gametip.colors = {}
  drow.scripts.OnEnter(drow)
  check("delete action in white", d.gametip.lines[1] == "Click to delete (confirms first)"
    and d.gametip.colors[1][1] == 1)
end

-- 90. Full vendor visit with the AutoGear guest: lower-rated gear sells.
do
  local w = newWorld()
  w.withAutoGear = true
  w.repairCan = false
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().junkOldGear = true
  w.equipped[1] = gear(w, { slot = "INVTYPE_HEAD", level = 400 })
  w.gearScores[w.equipped[1]] = 500
  local low = gear(w, { slot = "INVTYPE_HEAD", level = 300, price = 1000 })
  w.gearScores[low] = 100
  putBag(w, low)
  w.frame.onEvent(nil, "MERCHANT_SHOW")
  check("lower-rated guest gear sells", #w.sold == 1)
end

-- 91. No item level, zero guest score: zero is a score, and it loses.
-- (Forever gear with no ilvl whose AutoGear score is 0 must sell once
-- the equipped piece scores higher; the memo must not reread 0 as
-- unknown on the fallback pass.)
do
  local w = newWorld()
  w.withAutoGear = true
  w.repairCan = false
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().junkOldGear = true
  w.equipped[1] = gear(w, { slot = "INVTYPE_HEAD", level = 400 })
  w.gearScores[w.equipped[1]] = 500
  local low = gear(w, { slot = "INVTYPE_HEAD", level = 300, price = 1000 })
  w.levels[low] = nil -- the client gives no item level (Forever)
  w.levels[w.equipped[1]] = nil
  w.gearScores[low] = 0
  putBag(w, low)
  check("zero scores, not unknown", ns.gearScore(low, { scores = {} }) == 0)
  w.frame.onEvent(nil, "MERCHANT_SHOW")
  check("zero-scored gear sells", #w.sold == 1)
end

-- 92. /vv why names the verdict per gear piece.
do
  local w = newWorld()
  loadAddon(w)
  clientLoaded(w)
  w.equipped[1] = gear(w, { slot = "INVTYPE_HEAD", level = 400 })
  local old = gear(w, { slot = "INVTYPE_HEAD", level = 300, price = 1000 })
  local boe = gear(w, { slot = "INVTYPE_HEAD", level = 200, price = 1000,
    bindType = 2 })
  local near = gear(w, { slot = "INVTYPE_HEAD", level = 390, price = 1000 })
  putBag(w, old)
  putBag(w, boe)
  putBag(w, near)
  w.env.SlashCmdList.VOCVENDOR("why")
  check("why confirms open", w.playedSounds[1] == 850)
  check("sells verdict",
    w.printed[1] == "|cff66ccffVocVendor|r: sells: ilvl 300, 30 below 400 equipped: " .. old)
  check("boe verdict",
    w.printed[2] == "|cff66ccffVocVendor|r: Bind on Equip (off): " .. boe)
  check("gap verdict",
    w.printed[3] == "|cff66ccffVocVendor|r: within 30 ilvls of 400 equipped: " .. near)
  -- No item level and no guest score: the verdict says so.
  local v = newWorld()
  loadAddon(v)
  clientLoaded(v)
  v.equipped[1] = gear(v, { slot = "INVTYPE_HEAD", level = 400 })
  local unranked = gear(v, { slot = "INVTYPE_HEAD", level = 300, price = 1000 })
  v.levels[unranked] = nil
  v.levels[v.equipped[1]] = nil
  putBag(v, unranked)
  v.env.SlashCmdList.VOCVENDOR("why")
  check("missing score verdict",
    v.printed[1] == "|cff66ccffVocVendor|r: no gear score: " .. unranked)
  -- Empty bags answer instead of staying silent.
  local e = newWorld()
  local nse = loadAddon(e)
  clientLoaded(e)
  nse.diagOldGear()
  check("no gear answers",
    #e.playedSounds == 0
    and e.printed[1] == "|cff66ccffVocVendor|r: no gear in bags")
end

-- 93. Score-first: the guest outranks raw ilvl wherever it rates both
-- ends (Forever gear clusters within a point or two of ilvl while
-- stats differ, so an ilvl gap alone keeps nearly everything).
do
  local w = newWorld()
  w.withAutoGear = true
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().junkOldGear = true
  w.equipped[1] = gear(w, { slot = "INVTYPE_HEAD", level = 400 })
  w.gearScores[w.equipped[1]] = 500
  -- Equal ilvl but a lower guest score: a stat loser sells.
  local side = gear(w, { slot = "INVTYPE_HEAD", level = 400, price = 1000 })
  w.gearScores[side] = 100
  check("lower-scored sidegrade sells", ns.isOldGear(side, 1) == true)
  local why = {}
  ns.isOldGear(side, 1, nil, nil, why)
  check("score sell verdict",
    why.reason == "sells: score 100 vs 500 equipped")
  -- Higher ilvl but a lower guest score: the score still decides.
  local wrong = gear(w, { slot = "INVTYPE_HEAD", level = 410, price = 1000 })
  w.gearScores[wrong] = 100
  check("lower-scored higher-ilvl sells", ns.isOldGear(wrong, 1) == true)
  -- Higher guest score: the upgrade veto still holds.
  local up = gear(w, { slot = "INVTYPE_HEAD", level = 300, price = 1000 })
  w.gearScores[up] = 600
  check("higher-scored gear keeps", ns.isOldGear(up, 1) == false)
  -- Unscored candidate: the ilvl gap still covers it.
  local plain = gear(w, { slot = "INVTYPE_HEAD", level = 400, price = 1000 })
  check("unscored sidegrade keeps", ns.isOldGear(plain, 1) == false)
  local old = gear(w, { slot = "INVTYPE_HEAD", level = 300, price = 1000 })
  check("unscored old gear sells", ns.isOldGear(old, 30) == true)
  -- Scored candidate against unscored equipped: ilvl covers the pair.
  w.gearScores[w.equipped[1]] = nil
  local gapOld = gear(w, { slot = "INVTYPE_HEAD", level = 300, price = 1000 })
  w.gearScores[gapOld] = 50
  check("unscored equipped falls back to ilvl",
    ns.isOldGear(gapOld, 30) == true)
end

-- 93b. Zygor guest: the Gear Advisor veto holds, and its score ranks
-- like any other guest score (Forever without Pawn or AutoGear).
do
  local w = newWorld()
  w.withZygor = true
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().junkOldGear = true
  w.equipped[1] = gear(w, { slot = "INVTYPE_HEAD", level = 400 })
  w.zygorScores[w.equipped[1]] = 500
  local flagged = gear(w, { slot = "INVTYPE_HEAD", level = 100, price = 100 })
  w.zygorUpgrades[flagged] = true
  w.zygorScores[flagged] = 900
  putBag(w, flagged)
  check("Zygor upgrade never sells", ns.isOldGear(flagged, 30) == false)
  local why = {}
  ns.isOldGear(flagged, 30, nil, nil, why)
  check("Zygor veto verdict", why.reason == "Zygor rates it an upgrade")
  check("veto holds in the sweep", #ns.collectOldGear() == 0)
  w.zygorUpgrades[flagged] = nil
  -- Lower Advisor score sells, ties keep, unknown keeps.
  w.zygorScores[flagged] = 100
  check("lower-scored gear sells", ns.isOldGear(flagged, 30) == true)
  w.zygorScores[flagged] = 500
  check("score tie keeps", ns.isOldGear(flagged, 30) == false)
  w.zygorScores[flagged] = nil
  w.levels[flagged] = nil
  w.levels[w.equipped[1]] = nil
  check("no metric keeps", ns.isOldGear(flagged, 30) == false)
  -- Broken Advisor reads fail closed.
  w.env.ZGV.ItemScore.GetItemScore = function() error("boom") end
  w.env.ZGV.ItemScore.Upgrades.IsUpgrade = function() error("boom") end
  check("broken score keeps",
    ns.gearScore(flagged, { scores = {} }) == nil
    and ns.zygorSaysUpgrade(flagged) == false)
end

-- 93c. Zygor first, AutoGear fallback: with both raters installed the
-- Advisor score decides; where it cannot score, AutoGear still ranks.
-- Same ilvl throughout, so only a score sells (gap 1 keeps ties).
do
  local w = newWorld()
  w.withZygor = true
  w.withAutoGear = true
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().junkOldGear = true
  w.equipped[1] = gear(w, { slot = "INVTYPE_HEAD", level = 400 })
  w.zygorScores[w.equipped[1]] = 500
  w.gearScores[w.equipped[1]] = 100
  local cand = gear(w, { slot = "INVTYPE_HEAD", level = 400, price = 100 })
  w.zygorScores[cand] = 100
  w.gearScores[cand] = 50
  local why = {}
  check("Zygor outranks AutoGear",
    ns.gearScore(cand, { scores = {} }) == 100
    and ns.isOldGear(cand, 1, nil, nil, why) == true
    and why.reason == "sells: score 100 vs 500 equipped")
  -- Zygor silent on the pair: AutoGear ranks, and a split pair would
  -- not (its numbers never compare across scales).
  w.zygorScores[cand] = nil
  w.zygorScores[w.equipped[1]] = nil
  local why2 = {}
  check("AutoGear covers Zygor gaps",
    ns.gearScore(cand, { scores = {} }) == 50
    and ns.isOldGear(cand, 1, nil, nil, why2) == true
    and why2.reason == "sells: score 50 vs 100 equipped")
end

-- 93d. Zygor veto holds off the old-gear path too: expansion junk and
-- vendor wins keep what Gear Advisor flags.
do
  local w = newWorld()
  w.withZygor = true
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().sellLegion = true
  ns.opts().sellVendorWins = true
  w.equipped[1] = gear(w, { slot = "INVTYPE_HEAD", level = 400 })
  local flagged = gear(w, { level = 100, expansion = 6, price = 500 })
  w.zygorUpgrades[flagged] = true
  local fb, fs = putBag(w, flagged)
  check("Zygor upgrade keeps on the expansion path",
    ns.isExpansionJunk(flagged, fb, fs) == false)
  w.env.Auctionator = { API = { v1 = {
    GetAuctionPriceByItemID = function(_, _) return 99 end,
  } } }
  check("Zygor upgrade keeps on the vendor-wins path",
    ns.isVendorWins(flagged, fb, fs) == false)
end

-- 94. MERCHANT_SHOW sells even when the merchant frame is not shown
-- yet: the sale runs inside the SHOW dispatch, so a visibility check
-- alone reads false and every item reports "vendor closed".
do
  local w = newWorld()
  w.repairCan = false
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().junkOldGear = true
  w.equipped[1] = gear(w, { slot = "INVTYPE_HEAD", level = 400 })
  putBag(w, gear(w, { slot = "INVTYPE_HEAD", level = 300, price = 1000 }))
  w.merchantOpen = false -- frame hidden: SHOW dispatched before it shows
  w.frame.onEvent(nil, "MERCHANT_SHOW")
  check("SHOW sells with the frame hidden", #w.sold == 1)
  local blamed = false
  for _, line in ipairs(w.printed) do
    if line:find("vendor closed", 1, true) then blamed = true end
  end
  check("no vendor-closed report on open", blamed == false)
  w.frame.onEvent(nil, "MERCHANT_CLOSED")
  check("one deferred line for the visit", #w.printed == 1)
  -- After close, a late sale explains instead of attempting.
  local w2 = newWorld()
  local ns2 = loadAddon(w2)
  clientLoaded(w2)
  local link = gear(w2, { slot = "INVTYPE_HEAD", level = 300, price = 1000 })
  local b, s = putBag(w2, link)
  w2.merchantOpen = false
  local n, _, leftover = ns2.sellOldGearItems(
    { { link = link, bag = b, slot = s, price = 1000 } })
  check("closed vendor sells nothing", n == 0 and #w2.sold == 0)
  check("closed vendor says so", leftover[1].reason == "vendor closed")
end

-- 95. The visit sale waits a beat: clicks inside the SHOW dispatch
-- silently leave items in the bags (the session is not ready yet),
-- while a moment later they sell fine.
do
  local w = newWorld()
  w.withTimer = true
  w.repairCan = false
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().junkOldGear = true
  w.equipped[1] = gear(w, { slot = "INVTYPE_HEAD", level = 400 })
  putBag(w, gear(w, { slot = "INVTYPE_HEAD", level = 300, price = 1000 }))
  w.frame.onEvent(nil, "MERCHANT_SHOW")
  check("sale waits for the timer", #w.sold == 0 and #w.deferred == 1)
  for _, fn in ipairs(w.deferred) do fn() end
  w.deferred = {}
  check("deferred sale sells", #w.sold == 1)
  w.frame.onEvent(nil, "MERCHANT_CLOSED")
  check("visit line after close", #w.printed == 1)
  -- A visit closed before the timer fires sells nothing: selling
  -- outside a session would equip the gear.
  local c = newWorld()
  c.withTimer = true
  c.repairCan = false
  local nsc = loadAddon(c)
  clientLoaded(c)
  nsc.opts().junkOldGear = true
  c.equipped[1] = gear(c, { slot = "INVTYPE_HEAD", level = 400 })
  putBag(c, gear(c, { slot = "INVTYPE_HEAD", level = 300, price = 1000 }))
  c.frame.onEvent(nil, "MERCHANT_SHOW")
  c.frame.onEvent(nil, "MERCHANT_CLOSED")
  c.merchantOpen = false -- a real close hides the frame too
  for _, fn in ipairs(c.deferred) do fn() end
  check("closed visit sells nothing", #c.sold == 0)
  -- A failing timer API falls back to selling now.
  local f = newWorld()
  f.withTimer = true
  f.timerFails = true
  f.repairCan = false
  local nsf = loadAddon(f)
  clientLoaded(f)
  nsf.opts().junkOldGear = true
  f.equipped[1] = gear(f, { slot = "INVTYPE_HEAD", level = 400 })
  putBag(f, gear(f, { slot = "INVTYPE_HEAD", level = 300, price = 1000 }))
  f.frame.onEvent(nil, "MERCHANT_SHOW")
  check("broken timer sells now", #f.sold == 1)
end

-- 96. Click failures don't veto the consumable sale either: the rest
-- still sells and a transient refusal heals on the retry.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  local SC = w.env.Enum.ItemConsumableSubclass
  local weak = use(w, { sub = SC.Potion, price = 50,
    desc = "use: restores 20000 health." })
  local strong = use(w, { sub = SC.Potion, price = 200,
    desc = "use: restores 90000 health." })
  local wb, ws = putStack(w, weak, 1)
  local gb, gs = putStack(w, strong, 1)
  w.clickFails[wb .. ":" .. ws] = 1 -- first click silently skipped
  local n, value, leftover = ns.sellConsumableItems({
    { link = weak, bag = wb, slot = ws, price = 50, count = 1 },
    { link = strong, bag = gb, slot = gs, price = 200, count = 1 },
  })
  check("transient consumable heals", n == 2 and #leftover == 0)
  check("skipped click not recorded", #w.sold == 2 and value == 50 + 200)
end

-- 97. Failed rows carry the discriminating facts: the slot lock state
-- and the engine's own error during the visit.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().junkOldGear = true
  w.equipped[1] = gear(w, { slot = "INVTYPE_HEAD", level = 400 })
  w.frame.onEvent(nil, "MERCHANT_SHOW") -- empty bags: arms the session
  w.frame.onEvent(nil, "UI_ERROR_MESSAGE", 1, "ERR_VENDOR_DOESNT_BUY")
  check("engine error recorded", ns.lastVendorError == "ERR_VENDOR_DOESNT_BUY")
  local plain = gear(w, { slot = "INVTYPE_HEAD", level = 300, price = 1000 })
  local pb, ps = putBag(w, plain)
  local held = gear(w, { slot = "INVTYPE_HEAD", level = 310, price = 1000 })
  local hb, hs = putBag(w, held)
  w.stuck[pb .. ":" .. ps] = true
  w.stuck[hb .. ":" .. hs] = true
  w.locked[hb .. ":" .. hs] = true
  w.emitVendorError = "ERR_VENDOR_DOESNT_BUY" -- the engine refusing clicks
  local n, _, leftover = ns.sellOldGearItems({
    { link = plain, bag = pb, slot = ps, price = 1000 },
    { link = held, bag = hb, slot = hs, price = 1000 },
  })
  check("nothing sold", n == 0)
  check("engine error attached",
    leftover[1].detail == "ERR_VENDOR_DOESNT_BUY")
  check("lock state attached",
    leftover[2].detail == "locked, ERR_VENDOR_DOESNT_BUY")
  ns.reportLeftover(leftover)
  check("rows read the facts",
    w.printed[2] == "  " .. plain .. " (still in bags; ERR_VENDOR_DOESNT_BUY)"
    and w.printed[3] == "  " .. held
      .. " (still in bags; locked, ERR_VENDOR_DOESNT_BUY)")
  -- Next sale starts clean: no stale error, no stale detail.
  w.frame.onEvent(nil, "UI_ERROR_MESSAGE", 1, "SOME_OTHER_ERROR")
  check("session closed drops errors", (function()
    w.frame.onEvent(nil, "MERCHANT_CLOSED")
    w.frame.onEvent(nil, "UI_ERROR_MESSAGE", 1, "ERR_VENDOR_DOESNT_BUY")
    return ns.lastVendorError == "SOME_OTHER_ERROR"
  end)())
end

-- 98. Use macros stay off until opted in: no macros on bag changes,
-- and /vv use reports the picks with a toggle hint.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  check("use macros manual opt-in", ns.MANUAL_OPT_IN.useMacros == true)
  local SC = w.env.Enum.ItemConsumableSubclass
  local bread = use(w, { sub = SC.Fooddrink,
    desc = "use: restores 30000 health over 27 sec. must remain seated." })
  putStack(w, bread, 1)
  w.frame.onEvent(nil, "PLAYER_LOGIN")
  w.frame.onEvent(nil, "BAG_UPDATE_DELAYED")
  check("disabled creates nothing", next(w.macros) == nil)
  w.env.SlashCmdList.VOCVENDOR("use")
  check("use reports the ranks",
    w.printed[1] == "|cff66ccffVocVendor|r: best consumables:")
  check("use names the winner", w.printed[2] == "  food: " .. bread)
  check("use hints at the toggle",
    w.printed[#w.printed]
      == "  macros off (Settings > AddOns > VocVendor to maintain them)")
end

-- 99. Enabling points one macro per quick-use slot at the sell
-- winner; restocks rewrite, unchanged winners write nothing.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().useMacros = true
  w.unitStats = { [1] = 500, [2] = 100, [4] = 100 }
  local SC = w.env.Enum.ItemConsumableSubclass
  local weakFood = use(w, { sub = SC.Fooddrink, price = 50,
    desc = "use: restores 10000 health over 27 sec. must remain seated." })
  local strongFood = use(w, { sub = SC.Fooddrink, price = 200,
    desc = "use: restores 50000 health over 27 sec. must remain seated." })
  local weakPot = use(w, { sub = SC.Potion, price = 50,
    desc = "use: restores 20000 health." })
  local strongPot = use(w, { sub = SC.Potion, price = 200,
    desc = "use: restores 90000 health." })
  putStack(w, weakFood, 1)
  putStack(w, strongFood, 1)
  putStack(w, weakPot, 1)
  putStack(w, strongPot, 1)
  w.frame.onEvent(nil, "BAG_UPDATE_DELAYED")
  check("food macro points at the winner",
    w.macros["VV Food"]
      and w.macros["VV Food"].body
        == "#showtooltip\n/use item:" .. w.itemIDs[strongFood])
  check("health macro points at the winner",
    w.macros["VV Health"]
      and w.macros["VV Health"].body
        == "#showtooltip\n/use item:" .. w.itemIDs[strongPot])
  check("character macros", w.macros["VV Food"].perChar == true)
  check("empty slots get no macros",
    w.macros["VV Drink"] == nil and w.macros["VV Mana"] == nil
      and w.macros["VV Bandage"] == nil)
  local bestFood = use(w, { sub = SC.Fooddrink, price = 300,
    desc = "use: restores 80000 health over 27 sec. must remain seated." })
  putStack(w, bestFood, 1)
  local editsBefore = w.macroEdits
  w.frame.onEvent(nil, "BAG_UPDATE_DELAYED")
  check("restock rewrites the macro",
    w.macros["VV Food"].body
      == "#showtooltip\n/use item:" .. w.itemIDs[bestFood])
  check("rewrite counted", w.macroEdits == editsBefore + 1)
  w.frame.onEvent(nil, "BAG_UPDATE_DELAYED")
  check("unchanged winner writes nothing",
    w.macroEdits == editsBefore + 1)
end

-- 100. Conjured (unsellable) food is a first-class pick for use.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().useMacros = true
  local SC = w.env.Enum.ItemConsumableSubclass
  local conjured = use(w, { sub = SC.Fooddrink, price = 0,
    desc = "use: restores 40000 health over 27 sec. must remain seated." })
  putStack(w, conjured, 1)
  w.frame.onEvent(nil, "BAG_UPDATE_DELAYED")
  check("zero-price winner gets a macro",
    w.macros["VV Food"]
      and w.macros["VV Food"].body
        == "#showtooltip\n/use item:" .. w.itemIDs[conjured])
  check("unsellable never reaches the sale",
    #ns.collectConsumableSale() == 0)
end

-- 101. A winner above the character's level is skipped; the usable
-- runner-up wins instead.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().useMacros = true
  w.playerLevel = 10
  local SC = w.env.Enum.ItemConsumableSubclass
  local high = use(w, { sub = SC.Fooddrink, minLevel = 60,
    desc = "use: restores 90000 health over 27 sec. must remain seated." })
  local low = use(w, { sub = SC.Fooddrink, minLevel = 5,
    desc = "use: restores 20000 health over 27 sec. must remain seated." })
  putStack(w, high, 1)
  putStack(w, low, 1)
  w.frame.onEvent(nil, "BAG_UPDATE_DELAYED")
  check("unusable winner skipped",
    w.macros["VV Food"]
      and w.macros["VV Food"].body
        == "#showtooltip\n/use item:" .. w.itemIDs[low])
  w.env.SlashCmdList.VOCVENDOR("use")
  check("use reports the usable winner",
    w.printed[2] == "  food: " .. low)
end

-- 102. Characters without mana keep no drink or mana macros.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().useMacros = true
  w.playerMana = 0
  local SC = w.env.Enum.ItemConsumableSubclass
  putStack(w, use(w, { sub = SC.Fooddrink,
    desc = "use: restores 50000 mana over 27 sec. must remain seated." }), 1)
  putStack(w, use(w, { sub = SC.Potion,
    desc = "use: restores 40000 mana." }), 1)
  putStack(w, use(w, { sub = SC.Fooddrink,
    desc = "use: restores 30000 health over 27 sec. must remain seated." }), 1)
  w.frame.onEvent(nil, "BAG_UPDATE_DELAYED")
  check("manaless keeps food", w.macros["VV Food"] ~= nil)
  check("manaless skips drink", w.macros["VV Drink"] == nil)
  check("manaless skips mana", w.macros["VV Mana"] == nil)
  local m = newWorld()
  local nsm = loadAddon(m)
  clientLoaded(m)
  nsm.opts().useMacros = true
  local SM = m.env.Enum.ItemConsumableSubclass
  putStack(m, use(m, { sub = SM.Fooddrink,
    desc = "use: restores 50000 mana over 27 sec. must remain seated." }), 1)
  putStack(m, use(m, { sub = SM.Potion,
    desc = "use: restores 40000 mana." }), 1)
  m.frame.onEvent(nil, "BAG_UPDATE_DELAYED")
  check("mana keeps drink", m.macros["VV Drink"] ~= nil)
  check("mana keeps mana", m.macros["VV Mana"] ~= nil)
end

-- 103. Combat and the open macro window park the update; combat end
-- and window close flush it. Missing macro APIs stay silent.
do
  local w = newWorld()
  w.withMacroFrame = true
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().useMacros = true
  local SC = w.env.Enum.ItemConsumableSubclass
  local plain = use(w, { sub = SC.Fooddrink,
    desc = "use: restores 30000 health over 27 sec. must remain seated." })
  putStack(w, plain, 1)
  w.combat = true
  w.frame.onEvent(nil, "BAG_UPDATE_DELAYED")
  check("combat parks the update",
    next(w.macros) == nil and ns.usePending == true)
  w.combat = false
  w.frame.onEvent(nil, "PLAYER_REGEN_ENABLED")
  check("combat end flushes", w.macros["VV Food"] ~= nil)
  local better = use(w, { sub = SC.Fooddrink,
    desc = "use: restores 80000 health over 27 sec. must remain seated." })
  putStack(w, better, 1)
  w.macroFrame:Show()
  w.frame.onEvent(nil, "BAG_UPDATE_DELAYED")
  check("open window parks",
    w.macros["VV Food"].body
      == "#showtooltip\n/use item:" .. w.itemIDs[plain]
      and ns.usePending == true)
  w.macroFrame:Hide()
  check("window close flushes",
    w.macros["VV Food"].body
      == "#showtooltip\n/use item:" .. w.itemIDs[better])
  local n = newWorld()
  n.noMacros = true
  local nsn = loadAddon(n)
  clientLoaded(n)
  nsn.opts().useMacros = true
  putStack(n, use(n, { sub = SC.Fooddrink,
    desc = "use: restores 30000 health over 27 sec. must remain seated." }), 1)
  n.frame.onEvent(nil, "BAG_UPDATE_DELAYED")
  check("missing macro APIs stay silent",
    next(n.macros) == nil and #n.printed == 0)
end

-- 104. Full character slots warn once and skip creation.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().useMacros = true
  for i = 1, 30 do w.env.CreateMacro("VV Old" .. i, 135268, "#showtooltip", true) end
  local SC = w.env.Enum.ItemConsumableSubclass
  putStack(w, use(w, { sub = SC.Fooddrink,
    desc = "use: restores 30000 health over 27 sec. must remain seated." }), 1)
  w.frame.onEvent(nil, "BAG_UPDATE_DELAYED")
  w.frame.onEvent(nil, "BAG_UPDATE_DELAYED")
  check("full slots skip creation", w.macros["VV Food"] == nil)
  check("full slots warn once", #w.printed == 1
    and w.printed[1] == "|cff66ccffVocVendor|r: macro slots are full, so VV Food was not created (free one up and run /vv use)")
end

-- 105. A Well Fed experience buff always wins the food slot, even
-- with weaker numbers than spec-fit stat food: the sale keeps it,
-- the macro and /vv use point at it.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().useMacros = true
  w.unitStats = { [1] = 500, [2] = 100, [4] = 100 }
  local SC = w.env.Enum.ItemConsumableSubclass
  local xp = use(w, { sub = SC.Fooddrink, price = 100,
    desc = "use: well fed. experience gain increased by 10% for 1 hour. restores 1000 health over 20 sec. must remain seated." })
  local strong = use(w, { sub = SC.Fooddrink, price = 200,
    desc = "use: increases strength by 5000 for 1 hour. restores 8000 health over 20 sec. must remain seated." })
  putStack(w, xp, 1)
  putStack(w, strong, 1)
  check("xp food outranks stronger stat food",
    ns.consumableBetter(ns.consumablePower(xp), ns.consumablePower(strong)) == true)
  check("xp food not outranked back",
    ns.consumableBetter(ns.consumablePower(strong), ns.consumablePower(xp)) == false)
  local sale = ns.collectConsumableSale()
  check("sale keeps the xp food",
    #sale == 1 and sale[1].link == strong)
  check("macro points at the xp food",
    ns.usePicks().food.link == xp)
  w.env.SlashCmdList.VOCVENDOR("use")
  check("use reports the xp food",
    w.printed[2] == "  food: " .. xp)
end

-- 106. Well Fed without experience (a retail stat feast) earns no
-- preference: numbers still decide.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  check("xp needs both words", ns.isXpFood("well fed. experience up") == true)
  check("feast is not xp food",
    ns.isXpFood("well fed. increases strength by 100.") == false)
  check("experience alone is not xp food",
    ns.isXpFood("gain experience.") == false)
  check("missing desc is not xp food", ns.isXpFood(nil) == false)
  local SC = w.env.Enum.ItemConsumableSubclass
  local feast = use(w, { sub = SC.Fooddrink,
    desc = "use: well fed. increases strength by 100 for 1 hour." })
  local plain = use(w, { sub = SC.Fooddrink,
    desc = "use: increases strength by 200 for 1 hour." })
  check("numbers still decide without experience",
    ns.consumableBetter(ns.consumablePower(feast), ns.consumablePower(plain)) == false)
end

-- 107. Merchant search dims non-matching goods like the bag search;
-- empty slots stay bright, and the box + update hook build on visit.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  w.merchantGoods = {
    "Pattern: Wisdom's Leather Belt",
    "Pattern: Stormrider's Leather Kilt",
    "Heavy Wool Bandage",
  }
  w.env.MerchantFrame.selectedTab = 1
  w.env.MerchantFrame.page = 1
  w.frame.onEvent(nil, "MERCHANT_SHOW")
  check("merchant box built", ns.merchantSearchBox ~= nil)
  check("update hook installed", w.hooks["MerchantFrame_Update"] ~= nil)
  local box = ns.merchantSearchBox
  box:SetText("kilt")
  box.scripts.OnTextChanged(box)
  check("match stays bright",
    ns.merchantRowHit[2] == true and w.merchantButtons[2].alpha == 1)
  check("non-matches dim",
    ns.merchantRowHit[1] == false and w.merchantButtons[1].alpha == 0.35)
  check("third dims", ns.merchantRowHit[3] == false)
  check("empty slots stay bright",
    ns.merchantRowHit[4] == true and w.merchantButtons[4].alpha == 1)
  check("hit count covers empty slots", ns.applyMerchantSearch() == 8)
end

-- 108. The filter follows the page: indices beyond the first page dim
-- by their own names, and the update hook re-applies after refreshes.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  for i = 1, 10 do w.merchantGoods[i] = "Pattern: Goods" .. i end
  w.merchantGoods[11] = "Pattern: Totemic Leather Leggings"
  w.merchantGoods[12] = "Heavy Wool Bandage"
  w.env.MerchantFrame.selectedTab = 1
  w.env.MerchantFrame.page = 2
  w.frame.onEvent(nil, "MERCHANT_SHOW")
  local box = ns.merchantSearchBox
  box:SetText("bandage")
  box.scripts.OnTextChanged(box)
  check("page-two miss dims",
    ns.merchantRowHit[1] == false and w.merchantButtons[1].alpha == 0.35)
  check("page-two match stays bright",
    ns.merchantRowHit[2] == true and w.merchantButtons[2].alpha == 1)
  w.hooks["MerchantFrame_Update"]()
  check("refresh re-applies the dim",
    ns.merchantRowHit[1] == false and w.merchantButtons[2].alpha == 1)
  box:SetText("")
  box.scripts.OnTextChanged(box)
  check("clearing restores the page", ns.applyMerchantSearch() == 10)
end

-- 109. The buyback tab parks the box and restores the rows; closing
-- the merchant clears the query.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  w.merchantGoods = { "Pattern: Stormrider's Leather Kilt" }
  w.env.MerchantFrame.selectedTab = 1
  w.frame.onEvent(nil, "MERCHANT_SHOW")
  local box = ns.merchantSearchBox
  box:SetText("kilt")
  box.scripts.OnTextChanged(box)
  w.env.MerchantFrame.selectedTab = 2
  w.hooks["MerchantFrame_Update"]()
  check("buyback parks the box", box.shown == false)
  check("buyback restores rows", w.merchantButtons[1].alpha == 1)
  w.env.MerchantFrame.selectedTab = 1
  w.hooks["MerchantFrame_Update"]()
  check("goods tab shows the box again", box.shown == true)
  w.env.MerchantFrame.scripts.OnHide(w.env.MerchantFrame)
  check("hide clears the box",
    box:GetText() == "" and ns.merchantSearch == "")
end

-- 110. Presence gates: no frame builds nothing and hooks nothing; no
-- item API still builds the box and stays silent.
do
  local w = newWorld()
  local ns = loadAddon(w)
  w.env.MerchantFrame = nil
  w.env.GetMerchantItemInfo = nil
  clientLoaded(w)
  w.frame.onEvent(nil, "MERCHANT_SHOW")
  check("no frame builds no box", ns.merchantSearchBox == nil)
  check("no frame installs no hook", ns.merchantSearchHooked == false)
  check("apply without frame stays silent", ns.applyMerchantSearch() == nil)
end
do
  local w = newWorld()
  local ns = loadAddon(w)
  w.env.MerchantFrame_Update = nil
  clientLoaded(w)
  w.frame.onEvent(nil, "MERCHANT_SHOW")
  check("no update installs no hook", ns.merchantSearchHooked == false)
end
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  w.env.GetMerchantItemInfo = nil
  w.env.C_MerchantFrame.GetItemInfo = nil
  w.merchantGoods = { "Pattern: Wisdom's Leather Belt" }
  w.frame.onEvent(nil, "MERCHANT_SHOW")
  check("box still builds without the API", ns.merchantSearchBox ~= nil)
  local box = ns.merchantSearchBox
  box:SetText("wisdom")
  box.scripts.OnTextChanged(box)
  check("refused read matches nothing typed",
    ns.merchantRowHit[1] == false)
end
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  w.env.C_MerchantFrame.GetItemInfo = nil
  w.merchantGoods = { "Light Shot", "Heavy Wool Bandage" }
  w.frame.onEvent(nil, "MERCHANT_SHOW")
  local box = ns.merchantSearchBox
  box:SetText("Shot")
  box.scripts.OnTextChanged(box)
  check("bare read falls back for the match",
    ns.merchantRowHit[1] == true and w.merchantButtons[1].alpha == 1)
  check("bare read falls back for the miss",
    ns.merchantRowHit[2] == false and w.merchantButtons[2].alpha == 0.35)
end

-- 111. Armor kits never compete with weapon oils: defense-only item
-- enhancements keep their own winner, so the best (and only) armor kit
-- never sells as a losing consumable beside a stronger oil.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  local SC = w.env.Enum.ItemConsumableSubclass
  local oil = use(w, { sub = SC.Itemenhancement, price = 100,
    desc = "use: grants +30 attack power for 1 hour." })
  local kit = use(w, { sub = SC.Itemenhancement, price = 100,
    desc = "use: permanently increase the armor value by 24." })
  check("oil stays weapon", ns.consumableCategory(oil) == "weapon")
  check("armor kit is armor", ns.consumableCategory(kit) == "armor")
  putStack(w, oil, 1)
  putStack(w, kit, 1)
  check("neither winner sells beside the other", #ns.collectConsumableSale() == 0)
  local w2 = newWorld()
  local ns2 = loadAddon(w2)
  clientLoaded(w2)
  local only = use(w2, { sub = SC.ItemenhancementTemporary, price = 100,
    desc = "use: permanently increase the armor value by 24." })
  putStack(w2, only, 1)
  check("only armor kit keeps", #ns2.collectConsumableSale() == 0)
  local mixed = use(w, { sub = SC.Itemenhancement, price = 100,
    desc = "use: permanently increase the attack power value by 6 and armor value by 24." })
  check("mixed enhancement keeps", ns.consumableCategory(mixed) == nil)
end

-- 112. Vendor wins is opt-in, stays off silently for returning players,
-- and needs price data even when on.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  check("vendor wins default off", ns.opts().sellVendorWins == false)
  check("vendor wins manual opt-in", ns.MANUAL_OPT_IN.sellVendorWins == true)
  check("collect disabled by default", #ns.collectVendorWins() == 0)
  ns.opts().sellVendorWins = true
  check("no guests means nothing qualifies", #ns.collectVendorWins() == 0)
  local o = newWorld()
  o.savedVars = { autoSell = false } -- an old DB missing the newer key
  local nso = loadAddon(o)
  o.env.GetServerTime = function() return 2000000 end
  clientLoaded(o)
  nso.opts()
  check("vendor wins stays off for returners", nso.opts().sellVendorWins == false)
  check("vendor wins untagged", nso.db.newSeen.sellVendorWins == nil)
  check("vendor wins never announced",
    not table.concat(o.printed, "\n"):find("sellVendorWins", 1, true))
end

-- 113. Vendor-wins collection: strictly above the auction net sells,
-- ties and missing data keep. The 5% cut decides the close ones.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().sellVendorWins = true
  local function mat(price)
    return gear(w, { slot = "", classID = 7, price = price, rarity = 1 })
  end
  local win = mat(1000)   -- vendor 1000 vs 500 gross (475 net): wins
  local lose = mat(1000)  -- vendor 1000 vs 2000 gross (1900 net): loses
  local fee = mat(1000)   -- vendor 1000 vs 1052 gross (999 net): the cut flips it
  local tie = mat(1000)   -- vendor 1000 vs 1053 gross (1000 net): tie keeps
  local nodata = mat(1000)
  putBag(w, win)
  putBag(w, lose)
  putBag(w, fee)
  putBag(w, tie)
  putBag(w, nodata)
  w.env.Auctionator = { API = { v1 = {
    GetAuctionPriceByItemID = function(_, id)
      if id == w.itemIDs[win] then return 500 end
      if id == w.itemIDs[lose] then return 2000 end
      if id == w.itemIDs[fee] then return 1052 end
      if id == w.itemIDs[tie] then return 1053 end
      return nil
    end,
  } } }
  local found = {}
  for _, it in ipairs(ns.collectVendorWins()) do found[it.link] = true end
  check("vendor-better collected", found[win] == true)
  check("fee-flipped collected", found[fee] == true)
  check("auction-better kept", found[lose] == nil)
  check("tie keeps", found[tie] == nil)
  check("no data keeps", found[nodata] == nil)
end

-- 114. Keep gates hold for vendor wins: protected, set, refused,
-- quest, collectible, gray, heirloom, tool, consumable, BoE, Warbound,
-- and kept disenchantables never qualify on price alone.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().sellVendorWins = true
  -- Every candidate vendors at 1000 against an auction net of 95.
  w.env.Auctionator = { API = { v1 = {
    GetAuctionPriceByItemID = function() return 100 end,
  } } }
  local function mat(o)
    o = o or {}
    if o.slot == nil then o.slot = "" end
    if o.classID == nil then o.classID = 7 end
    o.price = 1000
    if o.rarity == nil then o.rarity = 1 end
    return gear(w, o)
  end
  local plain = mat()
  putBag(w, plain)
  local guarded = mat()
  putBag(w, guarded)
  ns.toggleProtect(guarded)
  local setGear = mat()
  local sb, ss = putBag(w, setGear)
  w.equipSets[sb .. ":" .. ss] = true
  local refused = mat()
  local rb, rs = putBag(w, refused)
  w.noValues[rb .. ":" .. rs] = true
  local live = mat({ classID = 12 })
  putBag(w, live)
  local toy = mat()
  putBag(w, toy)
  w.toyInfo[w.itemIDs[toy]] = 1
  local gray = mat({ rarity = 0 })
  putBag(w, gray)
  local heir = mat({ rarity = 7 })
  putBag(w, heir)
  local WSC = w.env.Enum.ItemWeaponSubclass.Fishingpole
  local pole = mat({ slot = "INVTYPE_2HWEAPON", classID = 2, sub = WSC })
  putBag(w, pole)
  local SC = w.env.Enum.ItemConsumableSubclass
  local flask = use(w, { sub = SC.Flasksphials, price = 1000,
    desc = "use: increases strength by 300." })
  putBag(w, flask)
  local boe = mat({ bindType = 2 })
  putBag(w, boe)
  local warb = mat({ warbound = true })
  putBag(w, warb)
  local function found(link)
    for _, it in ipairs(ns.collectVendorWins()) do
      if it.link == link then return true end
    end
    return false
  end
  check("price winner collected", found(plain) == true)
  check("protected keeps", found(guarded) == false)
  check("equipment set keeps", found(setGear) == false)
  check("refused slot keeps", found(refused) == false)
  check("live quest keeps", found(live) == false)
  check("unowned toy keeps", found(toy) == false)
  check("gray never qualifies", found(gray) == false)
  check("heirloom never qualifies", found(heir) == false)
  check("profession tool keeps", found(pole) == false)
  check("consumable defers to its sale", found(flask) == false)
  check("BoE excluded by default", found(boe) == false)
  check("Warbound excluded by default", found(warb) == false)
  ns.opts().oldGearBoE = true
  ns.opts().oldGearWarbound = true
  check("BoE included when opted in", found(boe) == true)
  check("Warbound included when opted in", found(warb) == true)
  -- Enchanter with the keep on: epic gear diverts, whatever the price.
  w.canDE = true
  local epic = gear(w, { slot = "INVTYPE_HEAD", price = 1000 })
  putBag(w, epic)
  check("kept disenchantable diverts", found(epic) == false)
  ns.opts().keepDisenchantable = false
  check("keep off includes it", found(epic) == true)
  w.env.Auctionator.API.v1.GetDisenchantPriceByItemID = function() return 50000 end
  check("disenchant net above vendor holds", found(epic) == false)
end

-- 115. The vendor-wins sale counts whole stacks, holds what the auction
-- re-prices at the click, and honors a protection marked after collect.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().sellVendorWins = true
  local stack = gear(w, { slot = "", classID = 7, price = 100, rarity = 1 })
  local sb, ss = putStack(w, stack, 3)
  local single = gear(w, { slot = "", classID = 7, price = 100, rarity = 1 })
  local gb, gs = putBag(w, single)
  w.env.Auctionator = { API = { v1 = {
    GetAuctionPriceByItemID = function() return 10 end,
  } } }
  local n, value, leftover = ns.sellVendorWinsItems({
    { link = stack, bag = sb, slot = ss, price = 100, count = 3 },
    { link = single, bag = gb, slot = gs, price = 100, count = 1 },
  })
  check("stacks count fully", n == 4 and value == 400)
  check("both slots sold", #w.sold == 2)
  check("nothing left behind", #leftover == 0)
  -- Data changing between collect and click holds the item by name.
  local w2 = newWorld()
  local ns2 = loadAddon(w2)
  clientLoaded(w2)
  local rich = gear(w2, { slot = "", classID = 7, price = 100, rarity = 1 })
  local rb, rs = putBag(w2, rich)
  w2.env.Auctionator = { API = { v1 = {
    GetAuctionPriceByItemID = function() return 50000 end,
  } } }
  local n2, _, left2 = ns2.sellVendorWinsItems({
    { link = rich, bag = rb, slot = rs, price = 100, count = 1 },
  })
  check("repriced item held", n2 == 0 and #w2.sold == 0)
  check("hold names the auction net",
    #left2 == 1
    and left2[1].reason:find("auction worth more", 1, true) ~= nil
    and left2[1].reason:find("4g 75s net", 1, true) ~= nil)
  ns2.toggleProtect(rich)
  local _, _, left3 = ns2.sellVendorWinsItems({
    { link = rich, bag = rb, slot = rs, price = 100, count = 1 },
  })
  check("late protection holds", left3[1].reason == "protected")
end

-- 116. Vendor wins rides the visit: silent when off, one combined line
-- when on, and the manual dry-run names it without touching the
-- grays-only path.
do
  local w = newWorld()
  w.repairCan = false
  local ns = loadAddon(w)
  clientLoaded(w)
  putBag(w, gear(w, { slot = "", classID = 7, price = 1000, rarity = 1 }))
  w.env.Auctionator = { API = { v1 = {
    GetAuctionPriceByItemID = function() return 100 end,
  } } }
  w.frame.onEvent(nil, "MERCHANT_SHOW")
  check("opt-out sells nothing extra", #w.sold == 0)
  w.frame.onEvent(nil, "MERCHANT_CLOSED")
  check("opt-out silent", #w.printed == 0)
  ns.opts().sellVendorWins = true
  w.frame.onEvent(nil, "MERCHANT_SHOW")
  check("opt-in sells the winner", #w.sold == 1)
  w.frame.onEvent(nil, "MERCHANT_CLOSED")
  check("opt-in visit line",
    w.printed[1] == "|cff66ccffVocVendor|r: sold 1 item for 10s 0c")
  -- A slot claimed by old gear sells once, never twice.
  local c = newWorld()
  c.repairCan = false
  local nsc = loadAddon(c)
  clientLoaded(c)
  nsc.opts().junkOldGear = true
  nsc.opts().sellVendorWins = true
  c.equipped[1] = gear(c, { slot = "INVTYPE_HEAD", level = 400 })
  putBag(c, gear(c, { slot = "INVTYPE_HEAD", level = 300, price = 1000 }))
  c.env.Auctionator = { API = { v1 = {
    GetAuctionPriceByItemID = function() return 100 end,
  } } }
  c.frame.onEvent(nil, "MERCHANT_SHOW")
  check("claimed slot sells once", #c.sold == 1)
  check("no double-sell leftover", #c.printed == 0)
  -- Manual dry-run: header, row, popup data, and confirm.
  local m = newWorld()
  local nsm = loadAddon(m)
  clientLoaded(m)
  nsm.opts().sellVendorWins = true
  nsm.opts().autoSell = false
  nsm.opts().autoRepair = false
  local mat = gear(m, { slot = "", classID = 7, price = 1200, rarity = 1 })
  putBag(m, mat)
  m.env.Auctionator = { API = { v1 = {
    GetAuctionPriceByItemID = function() return 100 end,
  } } }
  m.frame.onEvent(nil, "MERCHANT_SHOW") -- installs the button hook
  m.hookedClick.OnClick(m.env.MerchantSellAllJunkButton)
  check("manual header names vendor wins",
    m.printed[1] == "|cff66ccffVocVendor|r: junk to sell (0 gray, 0 old gear, 0 expansion, 1 vendor wins):")
  check("manual lists the row", m.printed[2] == "  " .. mat .. " for 12s 0c")
  check("manual popup carries vendor wins",
    #m.popups == 1 and m.popups[1].data.vendorWins ~= nil
    and #m.popups[1].data.vendorWins == 1)
  check("blizzard click skipped", m.blizzClicked == false)
  m.env.StaticPopupDialogs.VOCVENDOR_SELL_JUNK.OnAccept(nil, m.popups[1].data)
  check("confirm sells vendor wins", #m.sold == 1)
  -- Vendor wins alone enable the native button.
  local b = newWorld()
  local nsb = loadAddon(b)
  clientLoaded(b)
  nsb.opts().sellVendorWins = true
  putBag(b, gear(b, { slot = "", classID = 7, price = 1000, rarity = 1 }))
  b.env.Auctionator = { API = { v1 = {
    GetAuctionPriceByItemID = function() return 100 end,
  } } }
  b.junkCount = 0
  nsb.refreshJunkButton()
  check("vendor wins alone enable the button", b.buttonEnabled == true)
end

-- 117. VV Scrolls points at the most useful scroll. A hunter's
-- agility scroll outranks a spirit scroll at equal numbers, stamina
-- beats another spec's primary stat, and a stronger number still
-- wins (the addon-wide strongest-wins contract); the sale and the
-- macro agree on the winner.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().useMacros = true
  w.unitStats = { [1] = 100, [2] = 500, [4] = 100 } -- agility main
  local SC = w.env.Enum.ItemConsumableSubclass
  local agi = use(w, { sub = SC.Scroll,
    desc = "use: increases agility by 50 for 30 min.", ilvl = 100 })
  local spirit = use(w, { sub = SC.Scroll,
    desc = "use: increases spirit by 50 for 30 min.", ilvl = 100 })
  local stam = use(w, { sub = SC.Scroll,
    desc = "use: increases stamina by 50 for 30 min.", ilvl = 100 })
  local int = use(w, { sub = SC.Scroll,
    desc = "use: increases intellect by 50 for 30 min.", ilvl = 100 })
  check("hunter agility outranks spirit",
    ns.consumableBetter(ns.consumablePower(agi),
      ns.consumablePower(spirit)) == true)
  check("stamina outranks another spec's primary",
    ns.consumableBetter(ns.consumablePower(stam),
      ns.consumablePower(int)) == true)
  check("another primary outranks spirit",
    ns.consumableBetter(ns.consumablePower(int),
      ns.consumablePower(spirit)) == true)
  local bigSpirit = use(w, { sub = SC.Scroll,
    desc = "use: increases spirit by 900 for 30 min.", ilvl = 50 })
  check("stronger off-spec number still wins",
    ns.consumableBetter(ns.consumablePower(bigSpirit),
      ns.consumablePower(agi)) == true)
  putStack(w, agi, 1)
  putStack(w, spirit, 1)
  w.frame.onEvent(nil, "BAG_UPDATE_DELAYED")
  check("scroll macro points at the agility scroll",
    w.macros["VV Scrolls"]
      and w.macros["VV Scrolls"].body
        == "#showtooltip\n/use item:" .. w.itemIDs[agi])
  local sale = ns.collectConsumableSale()
  check("sale keeps the scroll the macro points at",
    #sale == 1 and sale[1].link == spirit)
  w.env.SlashCmdList.VOCVENDOR("use")
  local reported = false
  for _, line in ipairs(w.printed) do
    if line == "  scroll: " .. agi then reported = true end
  end
  check("use reports the scroll winner", reported == true)
end

-- 118. VV Scrolls needs no mana, skips unusable scrolls, and stays
-- absent with no scrolls in the bags.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().useMacros = true
  w.playerMana = 0
  local SC = w.env.Enum.ItemConsumableSubclass
  local scroll = use(w, { sub = SC.Scroll,
    desc = "use: increases stamina by 50 for 30 min." })
  putStack(w, scroll, 1)
  w.frame.onEvent(nil, "BAG_UPDATE_DELAYED")
  check("manaless keeps scrolls",
    w.macros["VV Scrolls"]
      and w.macros["VV Scrolls"].body
        == "#showtooltip\n/use item:" .. w.itemIDs[scroll])
  local l = newWorld()
  local nsl = loadAddon(l)
  clientLoaded(l)
  nsl.opts().useMacros = true
  l.playerLevel = 10
  local SL = l.env.Enum.ItemConsumableSubclass
  local high = use(l, { sub = SL.Scroll, minLevel = 60,
    desc = "use: increases agility by 900 for 30 min." })
  local low = use(l, { sub = SL.Scroll, minLevel = 5,
    desc = "use: increases agility by 50 for 30 min." })
  putStack(l, high, 1)
  putStack(l, low, 1)
  l.frame.onEvent(nil, "BAG_UPDATE_DELAYED")
  check("unusable scroll skipped",
    l.macros["VV Scrolls"]
      and l.macros["VV Scrolls"].body
        == "#showtooltip\n/use item:" .. l.itemIDs[low])
  local e = newWorld()
  local nse = loadAddon(e)
  clientLoaded(e)
  nse.opts().useMacros = true
  e.frame.onEvent(nil, "BAG_UPDATE_DELAYED")
  check("no scrolls means no scroll macro",
    e.macros["VV Scrolls"] == nil)
  e.env.SlashCmdList.VOCVENDOR("use")
  local none = false
  for _, line in ipairs(e.printed) do
    if line == "  scroll: none in bags" then none = true end
  end
  check("use reports no scroll", none == true)
end

-- 119. Crafting reagents always keep: Pristine Hide (Uncommon reagent
-- from a checked expansion) never sells as expansion junk, vendor
-- wins, or grays.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().sellLegion = true
  -- Pristine Hide shape: Uncommon crafting reagent the vendor buys.
  local hide = gear(w, { slot = "", classID = 7, rarity = 2, level = 45,
    price = 50, expansion = 6, reagent = true })
  check("reagent flag reads", ns.isCraftingReagent(hide) == true)
  local plain = gear(w, { slot = "", classID = 7, rarity = 2, level = 45,
    price = 50, expansion = 6 })
  check("plain trade good is not a reagent",
    ns.isCraftingReagent(plain) == false)
  check("unknown link is not a reagent",
    ns.isCraftingReagent(nil) == false)
  local hb, hs = putBag(w, hide)
  check("checked-expansion reagent keeps",
    ns.isExpansionJunk(hide, hb, hs) == false)
  local pb, ps = putBag(w, plain)
  check("plain trade good still sells",
    ns.isExpansionJunk(plain, pb, ps) == true)
  check("reagent excluded from the sweep",
    #ns.collectExpansionJunk() == 1)
  -- Vendor wins never takes reagents, whatever the vendor offers.
  w.env.Auctionator = { API = { v1 = {
    GetAuctionPriceByItemID = function() return 1 end,
  } } }
  ns.opts().sellVendorWins = true
  check("reagent never vendor-wins",
    ns.isVendorWins(hide, hb, hs) == false)
  -- Poor reagents keep out of the bulk gray sale too.
  local g = newWorld()
  local nsg = loadAddon(g)
  clientLoaded(g)
  local poorReagent = gear(g, { slot = "", classID = 7, rarity = 0,
    price = 5, expansion = 6, reagent = true })
  local poorJunk = gear(g, { slot = "", classID = 0, rarity = 0,
    price = 5, expansion = 6 })
  local gb1, gs1 = putBag(g, poorReagent)
  putBag(g, poorJunk)
  g.noValues["0:" .. gs1] = false
  check("poor reagent collects as kept",
    #nsg.collectReagentGrays() == 1)
  check("kept grays union the reagent",
    #nsg.collectKeptGrays() == 1)
  g.junkCount = 2
  g.junkValue = 10
  nsg.sellGrays()
  check("bulk sale skipped for a reagent gray",
    g.junkSold ~= true and #g.sold == 1)
end

-- 120. Expansions are Retail-only: on Forever nothing is checked, the
-- rows stay hidden, and the collectors stay empty.
do
  local w = newWorld()
  w.forever = true
  local ns = loadAddon(w)
  clientLoaded(w)
  check("forever flavor",
    ns.FLAVOR == "forever" and ns.hasExpansions() == false)
  check("retail flavor by default",
    (function()
      local r = newWorld()
      local nsr = loadAddon(r)
      return nsr.FLAVOR == "retail" and nsr.hasExpansions() == true
    end)() == true)
  ns.opts().sellLegion = true
  check("forever never checked", ns.expansionChecked(6) == false)
  check("forever checklist empty", ns.anyExpansionChecked() == false)
  local legionGear = gear(w, { slot = "INVTYPE_HEAD", level = 395,
    rarity = 1, expansion = 6 })
  local lb, ls = putBag(w, legionGear)
  check("forever gear never expansion junk",
    ns.isExpansionJunk(legionGear, lb, ls) == false)
  check("forever sweep empty", #ns.collectExpansionJunk() == 0)
  local ap = gear(w, { classID = 0, expansion = 6, price = 0 })
  w.artifactPower[ap] = true
  local ab, as = putBag(w, ap)
  check("forever dead reason nil", ns.deadReason(ap, ab, as) == nil)
  check("forever delete list empty", #ns.collectDeadItems() == 0)
  check("forever hides expansion rows",
    w.settingsReg["VocVendor_sellLegion"] == nil
    and w.settingsReg["VocVendor_sellMidnight"] == nil)
  local headers = {}
  for _, h in ipairs(w.settingsHeaders) do headers[h.header] = true end
  check("forever hides the expansions header", headers["Expansions"] == nil)
  check("forever keeps four headers", #w.settingsHeaders == 4)
  check("forever fourteen checkboxes", w.settingsChecks == 14)
  -- The same bag on Retail still sells.
  local r = newWorld()
  local nsr = loadAddon(r)
  clientLoaded(r)
  nsr.opts().sellLegion = true
  local retailGear = gear(r, { slot = "INVTYPE_HEAD", level = 395,
    rarity = 1, expansion = 6 })
  local rb, rs = putBag(r, retailGear)
  check("retail still sells checked gear",
    nsr.isExpansionJunk(retailGear, rb, rs) == true)
end

-- 111. Fill Ammo hides without an ammo user and explains itself on slash.
do
  local w = newWorld() -- neither UnitUsesAmmo nor AmmoNeeded answers
  local ns = loadAddon(w)
  clientLoaded(w)
  w.env.MerchantFrame.selectedTab = 1
  w.frame.onEvent(nil, "MERCHANT_SHOW")
  check("no button shown without ammo user", ns.ammoButton == nil
    or ns.ammoButton.shown == false)
  check("scan empty without ammo user", #ns.scanMerchantAmmo() == 0)
  w.env.SlashCmdList.VOCVENDOR("ammo")
  check("slash ammo without ammo user",
    w.printed[#w.printed] == "|cff66ccffVocVendor|r: this character uses no ammo")
  check("no purchases without ammo user", #w.buys == 0)
end

-- 112. The goal scenario: level 41 hunter, empty 14-slot quiver, vendor
-- sells Jagged Arrow (req 40) - one click leaves 14 full stacks.
do
  local w = hunterWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  w.playerLevel = 41
  local jagged = ammo(w, { minLevel = 40 })
  sellAmmo(w, 1, jagged, { name = "Jagged Arrow", price = 1000 })
  w.env.MerchantFrame.selectedTab = 1
  w.frame.onEvent(nil, "MERCHANT_SHOW")
  check("ammo button shows", ns.ammoButton ~= nil and ns.ammoButton.shown == true)
  check("button names Fill Ammo", ns.ammoButton:GetText() == "Fill Ammo")
  ns.fillAmmo()
  check("fourteen stacks bought", #w.buys == 14)
  local units = 0
  for _, b in ipairs(w.buys) do units = units + b.qty end
  check("2800 units bought", units == 2800)
  check("paid per stack", w.money == 100000 - 14 * 1000)
  w.deferred[#w.deferred]() -- the confirm recounts after the beat
  check("confirm names fourteen stacks",
    w.printed[#w.printed] == "|cff66ccffVocVendor|r: filled ammo: 14x " .. jagged)
end

-- 113. Best means highest usable required level; too-high ammo never sells.
do
  local w = hunterWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  w.playerLevel = 41
  local rough = ammo(w, { minLevel = 1 })
  local jagged = ammo(w, { minLevel = 40 })
  local thorium = ammo(w, { minLevel = 50 })
  sellAmmo(w, 1, rough, { name = "Rough Arrow", price = 100 })
  sellAmmo(w, 2, jagged, { name = "Jagged Arrow", price = 1000 })
  sellAmmo(w, 3, thorium, { name = "Thorium Arrow", price = 5000 })
  local goods = ns.scanMerchantAmmo()
  check("too-high ammo skipped", #goods == 2 and goods[1].link == jagged)
  ns.fillAmmo()
  check("best ammo bought", #w.buys == 14 and w.buys[1].index == 2)
  w.deferred[#w.deferred]()
  check("confirm names the best",
    w.printed[#w.printed]:find("filled ammo: 14x " .. jagged, 1, true) ~= nil)
end

-- 114. Ammo type follows the equipped ammo: bullets never answer for arrows.
do
  local w = hunterWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  w.playerLevel = 41
  local bullets = ammo(w, { sub = 3, minLevel = 40 })
  w.equipped[0] = bullets -- gun loaded with bullets
  local arrows = ammo(w, { sub = 2, minLevel = 40 })
  sellAmmo(w, 1, arrows, { name = "Jagged Arrow", price = 1000 })
  check("wrong-type shelf skipped", #ns.scanMerchantAmmo() == 0)
  ns.fillAmmo()
  check("wrong type buys nothing",
    #w.buys == 0
    and w.printed[#w.printed] == "|cff66ccffVocVendor|r: no usable ammo from this vendor")
  sellAmmo(w, 2, bullets, { name = "Jagged Bullet", price = 1000 })
  check("matching type found", #ns.scanMerchantAmmo() == 1)
end

-- 115. Partial fills top up: ten full stacks plus four empty slots buy four.
do
  local w = hunterWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  w.playerLevel = 41
  local jagged = ammo(w, { minLevel = 40 })
  for slot = 1, 10 do putAmmo(w, 1, slot, jagged, 200) end
  sellAmmo(w, 1, jagged, { name = "Jagged Arrow", price = 1000 })
  ns.fillAmmo()
  check("only empty slots bought", #w.buys == 4)
  w.deferred[#w.deferred]()
  check("partial confirm counts four",
    w.printed[#w.printed]:find("filled ammo: 4x " .. jagged, 1, true) ~= nil)
end

-- 116. A partial stack tops up with one exact-quantity buy.
do
  local w = hunterWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  w.playerLevel = 41
  local jagged = ammo(w, { minLevel = 40 })
  for slot = 1, 13 do putAmmo(w, 1, slot, jagged, 200) end
  putAmmo(w, 1, 14, jagged, 50)
  sellAmmo(w, 1, jagged, { name = "Jagged Arrow", price = 1000 })
  ns.fillAmmo()
  check("one top-up buy", #w.buys == 1 and w.buys[1].qty == 150)
  w.deferred[#w.deferred]()
  check("top-up confirm counts units",
    w.printed[#w.printed]:find("filled ammo: 150x " .. jagged, 1, true) ~= nil)
end

-- 117. A full quiver buys nothing; a missing quiver names the fix.
do
  local w = hunterWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  w.playerLevel = 41
  local jagged = ammo(w, { minLevel = 40 })
  for slot = 1, 14 do putAmmo(w, 1, slot, jagged, 200) end
  sellAmmo(w, 1, jagged, { name = "Jagged Arrow", price = 1000 })
  ns.fillAmmo()
  check("full quiver buys nothing",
    #w.buys == 0
    and w.printed[#w.printed]:find("no room for", 1, true) ~= nil)
  local bare = newWorld()
  bare.usesAmmo = true
  local nsb = loadAddon(bare)
  clientLoaded(bare)
  bare.playerLevel = 41
  local plain = ammo(bare, { minLevel = 40 })
  sellAmmo(bare, 1, plain, { name = "Jagged Arrow", price = 1000 })
  nsb.fillAmmo()
  check("missing quiver names the fix",
    #bare.buys == 0
    and bare.printed[#bare.printed]:find("equip a quiver or ammo pouch first", 1, true) ~= nil)
end

-- 118. Gold caps the order; an empty purse explains itself.
do
  local w = hunterWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  w.playerLevel = 41
  w.money = 2500
  local jagged = ammo(w, { minLevel = 40 })
  sellAmmo(w, 1, jagged, { name = "Jagged Arrow", price = 1000 })
  ns.fillAmmo()
  local units = 0
  for _, b in ipairs(w.buys) do units = units + b.qty end
  check("gold caps units", units == 500)
  w.deferred[#w.deferred]()
  check("capped confirm counts units",
    w.printed[#w.printed]:find("filled ammo: 500x " .. jagged, 1, true) ~= nil)
  local poor = hunterWorld()
  local nsp = loadAddon(poor)
  clientLoaded(poor)
  poor.playerLevel = 41
  poor.money = 0
  local cheap = ammo(poor, { minLevel = 40 })
  sellAmmo(poor, 1, cheap, { name = "Jagged Arrow", price = 1000 })
  nsp.fillAmmo()
  check("empty purse buys nothing",
    #poor.buys == 0
    and poor.printed[#poor.printed]:find("not enough gold", 1, true) ~= nil)
end

-- 119. Extended-cost goods and empty shelves never qualify.
do
  local w = hunterWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  w.playerLevel = 41
  local token = ammo(w, { minLevel = 40 })
  sellAmmo(w, 1, token, { name = "Token Arrow", hasExtendedCost = true })
  local gone = ammo(w, { minLevel = 40 })
  sellAmmo(w, 2, gone, { name = "Gone Arrow", numAvailable = 0 })
  check("unsellable shelf skipped", #ns.scanMerchantAmmo() == 0)
end

-- 120. The button tracks the moment: setting, shelf, and tab.
do
  local w = hunterWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  w.playerLevel = 41
  local jagged = ammo(w, { minLevel = 40 })
  sellAmmo(w, 1, jagged, { name = "Jagged Arrow", price = 1000 })
  w.env.MerchantFrame.selectedTab = 1
  w.frame.onEvent(nil, "MERCHANT_SHOW")
  check("button shows on the goods tab", ns.ammoButton.shown == true)
  w.env.MerchantFrame.selectedTab = 2
  w.frame.onEvent(nil, "MERCHANT_UPDATE")
  check("button hides on buyback", ns.ammoButton.shown == false)
  w.env.MerchantFrame.selectedTab = 1
  w.frame.onEvent(nil, "MERCHANT_UPDATE")
  check("button returns on goods", ns.ammoButton.shown == true)
  ns.opts().fillAmmo = false
  w.frame.onEvent(nil, "MERCHANT_UPDATE")
  check("setting hides the button", ns.ammoButton.shown == false)
  ns.opts().fillAmmo = true
  w.merchantAmmo = {}
  w.merchantGoods = {}
  w.frame.onEvent(nil, "MERCHANT_UPDATE")
  check("button hides without ammo on the shelf", ns.ammoButton.shown == false)
  sellAmmo(w, 1, jagged, { name = "Jagged Arrow", price = 1000 })
  w.frame.onEvent(nil, "MERCHANT_UPDATE")
  check("button returns with ammo to buy", ns.ammoButton.shown == true)
  ns.ammoButton.scripts.OnEnter(ns.ammoButton)
  check("tooltip names the pick", w.gametip.title == "Fill Ammo"
    and w.gametip.lines[1] == "Fill with " .. jagged)
  for slot = 1, 14 do putAmmo(w, 1, slot, jagged, 200) end
  w.frame.onEvent(nil, "BAG_UPDATE") -- the fill lands: nothing left to do
  check("button hides on a full quiver", ns.ammoButton.shown == false)
end

-- 121. /vv ammo fills from chat; a soul bag never counts as a quiver.
do
  local w = hunterWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  w.playerLevel = 41
  local jagged = ammo(w, { minLevel = 40 })
  sellAmmo(w, 1, jagged, { name = "Jagged Arrow", price = 1000 })
  -- Bag 2: a restricted soul bag full of shards beside the real quiver.
  w.bagSizes[2] = 20
  w.bagFamilies[2] = 8
  w.bags[2] = {}
  local shard = "item:shard1"
  w.itemIDs[shard] = 9001
  w.classIDs[shard] = 0
  w.subclassIDs[shard] = 8
  w.bags[2][1] = shard
  w.stackCounts["2:1"] = 5
  local bags = ns.ammoBags()
  check("soul bag excluded", #bags == 1 and bags[1] == 1)
  w.env.SlashCmdList.VOCVENDOR("ammo")
  check("slash ammo fills", #w.buys == 14)
  w.deferred[#w.deferred]()
  check("slash confirm fills fourteen",
    w.printed[#w.printed]:find("filled ammo: 14x " .. jagged, 1, true) ~= nil)
end

-- 122. Without the bag buttons, a restricted bag holding only ammo counts,
-- and an empty restricted bag fills when nothing confirmed.
do
  local w = hunterWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  w.env.CharacterBag0Slot = nil -- client without the bag buttons
  local bags = ns.ammoBags()
  check("empty restricted bag fills button-less", #bags == 1 and bags[1] == 1)
  w.bagFamilies[2] = 8
  w.bagSizes[2] = 20
  w.bags[2] = {}
  local bags2 = ns.ammoBags()
  check("button-less empties all count", #bags2 == 2)
end

-- 123. The reserves vote: an empty ammo slot plus arrows in the quiver
-- buys arrows, never bullets, with no family data at all.
do
  local w = hunterWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  w.playerLevel = 41
  local arrows = ammo(w, { sub = 2, minLevel = 40 })
  for slot = 1, 3 do putAmmo(w, 1, slot, arrows, 200) end
  local bullets = ammo(w, { sub = 3, minLevel = 40 })
  sellAmmo(w, 1, arrows, { name = "Jagged Arrow", price = 1000 })
  sellAmmo(w, 2, bullets, { name = "Jagged Bullet", price = 1000 })
  local want = ns.wantAmmo()
  check("reserves vote names the arrow subclass",
    want.sub == 2 and want.family == 1)
  local goods = ns.scanMerchantAmmo()
  check("vote excludes bullets", #goods == 1 and goods[1].link == arrows)
  ns.fillAmmo()
  check("vote fills arrows", #w.buys == 11 and w.buys[1].index == 1)
  w.deferred[#w.deferred]()
  check("vote confirm counts arrows",
    w.printed[#w.printed]:find("filled ammo: 11x " .. arrows, 1, true) ~= nil)
end

-- 124. The family match: an empty slot and an empty quiver still pick the
-- ammo that fits the quiver, by family numbers alone.
do
  local w = hunterWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  w.playerLevel = 41
  local arrows = ammo(w, { sub = 2, minLevel = 40 })
  local bullets = ammo(w, { sub = 3, minLevel = 40 })
  w.itemFamilies[arrows] = 1 -- the quiver's family
  w.itemFamilies[bullets] = 2 -- some other pouch's family
  sellAmmo(w, 1, arrows, { name = "Jagged Arrow", price = 1000 })
  sellAmmo(w, 2, bullets, { name = "Jagged Bullet", price = 1000 })
  local want = ns.wantAmmo()
  check("empty quiver wants its family",
    want.sub == nil and want.family == 1)
  local goods = ns.scanMerchantAmmo()
  check("family excludes bullets", #goods == 1 and goods[1].link == arrows)
  -- The ID fallback: a family keyed by item ID resolves the same way.
  w.itemFamilies[arrows] = nil
  w.itemFamilies[w.itemIDs[arrows]] = 1
  check("family resolves by item ID", ns.ammoFamily(arrows) == 1)
end

-- 125. A bullet pouch's empty slots never inflate an arrow order: a full
-- quiver plus an empty 20-slot pouch buys nothing.
do
  local w = hunterWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  w.playerLevel = 41
  local arrows = ammo(w, { sub = 2, minLevel = 40 })
  for slot = 1, 14 do putAmmo(w, 1, slot, arrows, 200) end
  w.bagSizes[2] = 20
  w.bagFamilies[2] = 2
  w.bags[2] = {}
  w.itemFamilies[arrows] = 1
  sellAmmo(w, 1, arrows, { name = "Jagged Arrow", price = 1000 })
  ns.fillAmmo()
  check("wrong-family empties buy nothing",
    #w.buys == 0
    and w.printed[#w.printed]:find("no room for", 1, true) ~= nil)
end

-- 126. An empty pouch beside a confirmed quiver stays out of the bags, and
-- unknown ammo families stay eligible: the quiver still resolves its
-- family, both types scan, and only the quiver's own slots fill.
do
  local w = hunterWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  w.playerLevel = 41
  w.bagSizes[2] = 20
  w.bagFamilies[2] = 2
  w.bags[2] = {}
  local arrows = ammo(w, { sub = 2, minLevel = 40 })
  local bullets = ammo(w, { sub = 3, minLevel = 40 })
  sellAmmo(w, 1, arrows, { name = "Jagged Arrow", price = 1000 })
  sellAmmo(w, 2, bullets, { name = "Jagged Bullet", price = 1000 })
  local want = ns.wantAmmo()
  check("quiver resolves its family",
    want.sub == nil and want.family == 1)
  check("unknown families stay eligible", #ns.scanMerchantAmmo() == 2)
  ns.fillAmmo()
  check("pouch empties stay out of an arrow order", #w.buys == 14)
  w.deferred[#w.deferred]()
  check("mixed confirm names the winner",
    w.printed[#w.printed]:find("filled ammo: 14x " .. arrows, 1, true) ~= nil)
end

-- 127. Healthstones compete for VV Health: Consumable / Other with the
-- Classic/Forever "restores N life" word ranks as a healing potion, so a
-- 120-life Minor Healthstone outranks a 70-to-90 healing potion.
do
  local w = newWorld()
  local ns = loadAddon(w)
  clientLoaded(w)
  ns.opts().useMacros = true
  local SC = w.env.Enum.ItemConsumableSubclass
  local function cat(sub, desc)
    return ns.consumableCategory(use(w, { sub = sub, desc = desc }))
  end
  check("healthstone life routes to healpotion",
    cat(SC.Other, "use: instantly restores 120 life. (2 min cooldown)")
      == "healpotion")
  check("retail health percent routes to healpotion",
    cat(SC.Other, "use: instantly restores 25% health. (1 min cooldown)")
      == "healpotion")
  check("mana gem routes to manapotion",
    cat(SC.Other, "use: restores 10% mana. (2 min cooldown)") == "manapotion")
  local potion = use(w, { sub = SC.Potion, price = 50,
    desc = "use: restores 70 to 90 health." })
  local stone = use(w, { sub = SC.Other, price = 0,
    desc = "use: instantly restores 120 life. (2 min cooldown)." })
  putStack(w, potion, 1)
  putStack(w, stone, 1)
  w.frame.onEvent(nil, "BAG_UPDATE_DELAYED")
  check("healthstone outranks the weaker potion",
    w.macros["VV Health"]
      and w.macros["VV Health"].body
        == "#showtooltip\n/use item:" .. w.itemIDs[stone])
  check("unsellable stone never reaches the sale",
    #ns.collectConsumableSale() == 0)
end

print("ok - " .. passed .. " checks passed")
