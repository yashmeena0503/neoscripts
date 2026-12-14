local tabbar = require("tabbar")
local player = require("player")
local aotv = require("aotvUtils")
local mining = require("mining_core")
local inventory = require("inventory_utils")
local sm = require("goonStateMachine")

local Comms = {}

local list = {}

--- Re-reads the tab list and rebuilds the commission list.
--- @return table Array of {name, percent, done}; empty if the Commissions section is missing.
function Comms.update()
    local found = {}
    local inSection = false
    for _, line in ipairs(tabbar.getLines()) do
        if line:match("^Commissions:") then
            inSection = true
        elseif inSection then
            -- " Royal Mines Mithril: 0%" -> "Royal Mines Mithril", "0%"
            local name, value = line:match("^%s*(.-):%s*(.-)%s*$")
            if not name then break end -- blank line ends the section
            local percent = tonumber(value:match("([%d%.]+)%%"))
            local done = percent == 100 or value:upper():find("DONE") ~= nil
            found[#found + 1] = { name = name, percent = percent or (done and 100 or 0), done = done }
        end
    end
    list = found
    return list
end

--- Returns the commissions from the last update() call without re-reading the tab list.
--- @return table Array of {name, percent, done}.
function Comms.getList()
    return list
end

-- {x, y, z, aimY} = center of the block to etherwarp onto; optional aimY raises the aim only
local FORGE    = { 0.5, 148.5, -68.5 } -- where /warpforge lands
local TOP      = { 0.5, 165.5, -11.5 }
local TOP_LEFT = { 3.5, 165.5, -11.5 }

local paths = {
    forge = {},
    forge_emissary = { {10.5,152.5,-8.5}, {36.5,146.5,2.5}, {42.5,134.5,22.5, aimY = 0.7} },
    lava_springs = { TOP, {0.5,181.5,-28.5, aimY = 0.5}, {33.5,197.5,-5.5, aimY = 0.5}, {33.5,220.5,-9.5} },
    cliffside_veins = { TOP_LEFT, {33.5,144.5,-1.5} },
    rampart_quarry = { TOP, {-32.5,168.5,-30.5}, {-53.5,182.5,-60.5, aimY = 0.3} },
    upper_mines = { TOP, {-32.5,168.5,-30.5}, {-53.5,182.5,-60.5, aimY = 0.3}, {-64.5,161.5,-36.5, aimY = 0.5},
        {-110.5,167.5,-71.5, aimY = 0.5}, {-130.5,174.5,-73.5, aimY = 0.5} },
    royal_mines = { TOP_LEFT, {38.5,149.5,6.5}, {76.5,145.5,30.5, aimY = 0.6}, {104.5,156.5,45.5},
        {149.5,167.5,23.5, aimY = 0.5} },
}

local trip -- { name, route, step, wait }

local function endTrip() -- tick hook only: touches input
    trip, aotv.holdSneak = nil, false
    aotv.isActive = false -- or a pending hop still right clicks after toggle-off, unsneaked
    player.input.setPressedSneak(false)
end

local function isAt(p)
    local pos = player.getPos()
    -- standing on the block puts your feet ~0.5 above its center
    return pos ~= nil and math.abs(pos.x - p[1]) < 0.5
        and math.abs(pos.y - p[2] - 0.5) < 0.6
        and math.abs(pos.z - p[3]) < 0.5
end

registerClientTick(function()
    if not trip or aotv.isActive then return end
    local target = trip.route[trip.step]

    if isAt(target) then
        trip.step, trip.wait = trip.step + 1, nil
        if not trip.route[trip.step] then
            local onArrive = trip.onArrive
            endTrip()
            if onArrive then onArrive() end
        end
    elseif not trip.wait then -- fire each hop once
        if trip.step == 1 then
            player.sendCommand("/warpforge")
        else
            local y = target[2]
            if target.aimY then y = y + target.aimY end -- no `or` here: LuaJ crash
            aotv.aotv(target[1], y, target[3])
        end
        trip.wait = 100
    else
        trip.wait = trip.wait - 1
        if trip.wait == 0 then -- don't let a missed hop resume later
            local pos = player.getPos()
            player.addMessage("§c[Comms] failed step " .. trip.step)
            player.addMessage(("§cexpected: %.1f, %.1f, %.1f"):format(table.unpack(target)))
            player.addMessage(("§carrived: %.1f, %.1f, %.1f"):format(pos.x, pos.y, pos.z))
            endTrip()
        end
    end
end)

local function go(name, onArrive)
    -- every route starts at forge; skipped if you're already there
    trip = { route = { FORGE, table.unpack(paths[name]) }, step = 1, onArrive = onArrive }
    aotv.holdSneak = true
end

local LOCATIONS = {
    ["Royal Mines"] = "royal_mines",
    ["Cliffside Veins"] = "cliffside_veins",
    ["Rampart's Quarry"] = "rampart_quarry",
    ["Upper Mines"] = "upper_mines",
    ["Lava Springs"] = "lava_springs",
}
local ANYWHERE = "upper_mines" -- for plain "Mithril Miner" / "Titanium Miner"


-- "Upper Mines Titanium" -> "Upper Mines", "Titanium"; "Mithril Miner" -> "Mithril", "Miner"
local function pickTask(list)
    local spot, titanium, anywhere = nil, false, false
    for _, c in ipairs(list) do
        local head, tail = c.name:match("^(.+) (%a+)$")
        if not c.done then
            if tail == "Miner" and (head == "Mithril" or head == "Titanium") then
                anywhere = true
                if head == "Titanium" then titanium = true end
            elseif not spot and LOCATIONS[head] and (tail == "Mithril" or tail == "Titanium") then
                spot = LOCATIONS[head]
                if tail == "Titanium" then titanium = true end
            end
        end
    end
    -- located comms win, since mining there also advances the "Miner" ones
    if not spot and anywhere then spot = ANYWHERE end
    return spot, titanium
end

local function anyDone(list)
    for _, c in ipairs(list) do
        if c.done then return true end
    end
    return false
end

local function selectDrill()
    local slot = inventory.findItemByDisplayNameInHotbar("Drill")
    if slot and slot >= 0 then player.input.setSelectedSlot(math.floor(slot)) end
end

local machine = sm.StateMachine:new()
local idle = machine:addState(sm.State:new("idle")) -- switch(nil) is ignored, so "off" is a state
local claiming = machine:addState(sm.State:new("claiming at forge emissary"))
local looking = machine:addState(sm.State:new("looking for task"))
local working = machine:addState(sm.State:new("mining"))

--- Starts the commission loop; safe to call from any hook.
--- @return nil
function Comms.start()
    machine:switch(looking)
end

--- Stops the loop, including travel and mining.
--- @param reason string Shown in chat.
--- @return nil
function Comms.stop(reason)
    machine:switch(idle)
    player.addMessage("§e[Comms] stopped: " .. reason)
end

--- Current state of the loop.
--- @return string|nil State name, nil when stopped.
function Comms.getState()
    local state = machine.pendingState or machine.currentState
    if state and state ~= idle then return state.name end
    return nil
end

-- callbacks run inside the tick hook, so touching input is safe
function idle:onEnter()
    if trip then endTrip() end
end

local CLAIM_SLOTS = { 11, 12, 14, 15 }

local function isClaimable(slot)
    local item = player.inventory.getStackFromContainer(slot)
    if not item then return false end
    local last = item.lore[#item.lore]
    if not last then return false end
    return last:gsub("§.", "") == "Click to claim rewards!"
end

-- step 1: travel, 2: click emissary, 3: wait for gui, 4: claim (entering a state resets step to 1)
function claiming:onEnter()
    go("forge_emissary", function()
        selectDrill()
        self.step, self.wait = 2, 10 -- wait pauses onUpdate so the slot swap registers
    end)
end

function claiming:onUpdate()
    if self.step == 1 then
        if not trip then Comms.stop("trip failed") end -- arrival bumps step, so this is a missed hop
    elseif self.step == 2 then
        player.input.leftClick()
        self.step = 3
    elseif self.step == 3 then
        local title = player.inventory.getChestTitle()
        if player.inventory.isAnyScreenOpened() and title and title:find("Commissions") then
            self.step, self.index, self.wait = 4, 1, 5 -- items can arrive after the title
        end
    else
        for i = self.index, #CLAIM_SLOTS do
            if isClaimable(CLAIM_SLOTS[i]) then
                player.inventory.leftClick(CLAIM_SLOTS[i])
                self.index, self.wait = i + 1, 5
                return
            end
        end
        player.inventory.closeScreen()
        looking.wait = 40 -- let the tab list drop the DONE entries (wait survives the switch)
        machine:switch(looking)
    end
end

function looking:onUpdate()
    if self.step == 1 then
        local list = Comms.update()
        if anyDone(list) then machine:switch(claiming) return end
        local spot, titanium = pickTask(list)
        if not spot then self.wait = 20 return end
        working.titanium = titanium
        local route = paths[spot]
        if isAt(route[#route]) then -- disabled and re-enabled on location: skip the trip
            machine:switch(working)
            return
        end
        self.step = 2
        go(spot, function() machine:switch(working) end)
    elseif not trip then
        Comms.stop("trip failed")
    end
end

function working:onEnter()
    selectDrill()
    mining.setGroup("mithril")
    mining.setTitanium(self.titanium)
    self.wait = 5 -- sneak was just released; stand up before mining
end

function working:onUpdate()
    if self.step == 1 then
        mining.start()
        self.step = 2
    elseif not mining.isEnabled() then
        Comms.stop("miner was turned off") -- security
    elseif anyDone(Comms.update()) then
        machine:switch(claiming)
    else
        self.wait = 20
    end
end

function working:onExit()
    mining.stop()
    mining.setGroup(nil)
end

registerClientTick(function() machine:update() end)

registerCommand("comms", function(_, args)
    local line = type(args) == "table" and table.concat(args, " ") or tostring(args)
    if line:match("start") then
        Comms.start()
    elseif line:match("stop") then
        Comms.stop("by command")
    else
        local name = line:match("goto%s+([%w_]+)")
        if paths[name] then go(name) else player.addMessage("§c[Comms] unknown location") end
    end
end)

return Comms
