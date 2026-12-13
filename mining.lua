local player = require("player")
local keys = require("keys")
local imgui = require("imgui")
local mining = require("mining_core")
local comms = require("comms")
local inventory = require("inventory_utils")

local toggleKey = keys.KEY_G
local rebinding = false

local selectDrill = false

local function toggle()
    if mining.isEnabled() then
        mining.stop()
    else
        selectDrill = true
        mining.start()
    end
end

registerKeyEvent(function(key, action)
    if action ~= "Press" then return end
    if rebinding then
        toggleKey = key
        rebinding = false
    elseif key == toggleKey then
        toggle()
    elseif key == keys.KEY_HOME then
        mining.setDebug(not mining.isDebug())
        player.addMessage("§7[§6Hypixel Cry§7] §7Debug: " .. (mining.isDebug() and "§aON" or "§cOFF"))
    end
end)

local function status(ctx, y, label, on)
    ctx.renderText(5, y, label .. ": " .. (on and "ON" or "OFF"), on and 85 or 255, on and 255 or 85, 85, 255, true, 1)
end

local ticks = 0
registerClientTick(function()
    if selectDrill then
        selectDrill = false
        local slot = inventory.findItemByDisplayNameInHotbar("Drill")
        if slot then player.input.setSelectedSlot(slot) end
    end
    ticks = ticks + 1
    if ticks % 20 == 0 then comms.update() end
end)

register2DRenderer(function(ctx)
    status(ctx, 5, "Enabled", mining.isEnabled())

    for i, c in ipairs(comms.getList()) do
        local r, g, b = 170, 170, 170
        local text = c.name .. " " .. c.percent .. "%"
        if c.done then r, g, b, text = 85, 255, 85, c.name end
        ctx.renderText(5, 17 + (i - 1) * 12, text, r, g, b, 255, true, 1)
    end
end)

registerImGuiRenderEvent(function()
    if not player.inventory.isAnyScreenOpened() then return end
    if imgui.begin("Mining", 1 << 16) then
        pcall(function()
            local changed = imgui.checkbox("Enabled", mining.isEnabled())
            if changed then toggle() end

            local _, t = imgui.checkbox("Mine titanium", mining.isTitanium())
            if t ~= mining.isTitanium() then mining.setTitanium(t) end

            local _, d = imgui.checkbox("Debug", mining.isDebug())
            mining.setDebug(d)

            local name = keys.id_to_name(toggleKey) or tostring(toggleKey)
            if imgui.button(rebinding and "Press a key..." or ("Toggle key: " .. name), 0, 0) then
                rebinding = true
            end
        end)
    end
    imgui.endBegin()
end)
