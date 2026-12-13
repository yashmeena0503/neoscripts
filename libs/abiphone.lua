-- abiphone.lua
-- Library for calling NPCs through the Abiphone.
-- Finds an Abiphone in the hotbar (by skyblock_id substring, because the ids
-- differ: ABIPHONE, ABIPHONE_X_PLUS, ABIPHONE_XI ...), opens it with useItem,
-- waits for a GUI with "Abiphone" in the title, finds the NPC by name
-- (contains, colors stripped) and clicks it. Every step has a timeout.
--
-- Example:
--   local abiphone = require("abiphone")
--   local player   = require("player")
--
--   abiphone.call("Sirius", function(success)
--       player.addMessage(success and "§aCalling Sirius" or "§cCall failed")
--   end)
--
-- Example with options:
--   abiphone.call("Sirius", callback, {
--       abiphone_id      = "ABIPHONE", -- skyblock_id substring
--       select_delay     = 3,          -- ticks between slot switch and useItem
--       open_timeout     = 80,         -- ticks to wait for the GUI to open
--       search_timeout   = 60,         -- ticks to search for the NPC in the GUI
--       click_delay_min  = 3,          -- pause between page clicks
--       click_delay_max  = 6,
--       max_pages        = 5,          -- how many times "Next Page" may be clicked
--       post_click_delay = 3,          -- ticks after the NPC click until callback(true)
--   })
--
-- Result:
--   callback(false) — no Abiphone in the hotbar / timeout (GUI is closed) / GUI closed by hand
--   callback(true)  — the NPC was clicked (call started, GUI is left open)
---@class abiphone
local abiphone = {}

local string_find  = string.find
local string_lower = string.lower
local string_gsub  = string.gsub
local math_random  = math.random

local player = require("player")

local GUI_TITLE     = "abiphone"   -- GUI title (case-insensitive match)
local NEXT_PAGE     = "next page"  -- contacts page-flip button

local DEFAULT_ABIPHONE_ID      = "ABIPHONE"
local DEFAULT_SELECT_DELAY     = 3
local DEFAULT_OPEN_TIMEOUT     = 80
local DEFAULT_SEARCH_TIMEOUT   = 60
local DEFAULT_CLICK_DELAY_MIN  = 3
local DEFAULT_CLICK_DELAY_MAX  = 6
local DEFAULT_MAX_PAGES        = 5
local DEFAULT_POST_CLICK_DELAY = 3
local PAGE_COOLDOWN            = 3   -- minimum tick interval between page clicks
local MAX_SLOT_RETRIES         = 5

local running        = false
local phase          = nil   -- "select" | "open" | "search" | "post"
local timer          = 0
local pages          = 0
local retries        = 0
local click_wait     = 0
local target_name    = nil
local item_slot      = 0
local config         = nil
local done_callback  = nil
local ticker         = nil

local function strip_colors(text)
    return (string_gsub(text or "", "§.", ""))
end

-- Case-insensitive contains without pattern magic
local function contains(text, what)
    if not text or not what then return false end
    return string_find(string_lower(text), string_lower(what), 1, true) ~= nil
end

local function random_delay(minimum, maximum)
    if not minimum or minimum <= 0 then return 0 end
    if not maximum or maximum < minimum then maximum = minimum end
    return math_random(minimum, maximum)
end

--- Find the Abiphone hotbar slot whose skyblock_id contains `id`.
--- @param id string skyblock_id substring
--- @return number? slot 0..8
local function find_abiphone_slot(id)
    for slot = 0, 8 do
        local stack = player.inventory.getStack(slot)
        if stack and stack.skyblock_id and contains(stack.skyblock_id, id) then
            return slot
        end
    end
    return nil
end

--- Find a container slot whose display name contains `name`.
--- @param name string display name substring
--- @return number? slot
local function find_named_slot(name)
    local total = player.inventory.getContainerSlots()
    if not total or total <= 0 then return nil end
    for slot = 0, total - 1 do
        local stack = player.inventory.getStackFromContainer(slot)
        if stack and stack.display_name and contains(strip_colors(stack.display_name), name) then
            return slot
        end
    end
    return nil
end

local function cleanup()
    running       = false
    phase         = nil
    timer         = 0
    pages         = 0
    retries       = 0
    click_wait    = 0
    target_name   = nil
    config        = nil
    done_callback = nil
    if ticker then unregisterClientTick(ticker) end
end

--- Finish the current call attempt and report the result.
--- @param success boolean
--- @param close_gui boolean close the open GUI (timeout / cancel)
local function finish(success, close_gui)
    if not running then return end
    local cb = done_callback
    if close_gui and player.inventory.isContainerScreenOpened() then
        player.inventory.closeScreen()
    end
    cleanup()
    if cb then cb(success) end
end

ticker = function()
    if not running then return end
    timer = timer + 1

    -- 1. Wait until the Abiphone slot becomes the selected one
    if phase == "select" then
        if timer < config.select_delay then return end
        if player.input.getSelectedSlot() ~= item_slot then
            retries = retries + 1
            if retries > MAX_SLOT_RETRIES then
                finish(false, true)
                return
            end
            player.input.setSelectedSlot(item_slot)
            timer = 0
            return
        end
        player.input.useItem()
        phase = "open"
        timer = 0
        pages = 0
        return
    end

    -- 2. Wait for the Abiphone GUI to open
    if phase == "open" then
        local title = player.inventory.getChestTitle()
        if title and contains(strip_colors(title), GUI_TITLE) then
            phase = "search"
            timer = 0
            click_wait = 0
            return
        end
        if timer >= config.open_timeout then
            finish(false, true)
        end
        return
    end

    -- 3. Search the NPC by name (flipping contact pages if needed)
    if phase == "search" then
        local title = player.inventory.getChestTitle()
        if not title or not contains(strip_colors(title), GUI_TITLE) then
            finish(false, false) -- GUI closed by hand / a different screen opened
            return
        end
        if click_wait > 0 then
            click_wait = click_wait - 1
            return
        end
        if timer >= config.search_timeout then
            finish(false, true)
            return
        end

        local slot = find_named_slot(target_name)
        if slot then
            player.inventory.leftClick(slot)
            phase = "post"
            timer = 0
            return
        end

        if pages < config.max_pages then
            local next_slot = find_named_slot(NEXT_PAGE)
            if next_slot then
                player.inventory.leftClick(next_slot)
                pages = pages + 1
                click_wait = random_delay(config.click_delay_min, config.click_delay_max)
                if click_wait < PAGE_COOLDOWN then click_wait = PAGE_COOLDOWN end
            end
        end
        return
    end

    -- 4. NPC clicked, give the game a few ticks to start the call
    if phase == "post" then
        if timer >= config.post_click_delay then
            finish(true, false)
        end
    end
end

--- Call an NPC through the Abiphone.
--- @param npc_name string NPC name (contains, case-insensitive, colors ignored)
--- @param callback fun(success: boolean)? true — the call started, false — no Abiphone / timeout
--- @param options table? Settings (see the file header)
--- @return boolean started true if the attempt was started (the callback is still called)
function abiphone.call(npc_name, callback, options)
    if running then
        finish(false, false) -- cancel the previous attempt
    end

    if not npc_name or npc_name == "" then
        if callback then callback(false) end
        return false
    end

    options = options or {}
    local slot = find_abiphone_slot(options.abiphone_id or DEFAULT_ABIPHONE_ID)
    if not slot then
        if callback then callback(false) end
        return false
    end

    config = {
        select_delay     = options.select_delay or DEFAULT_SELECT_DELAY,
        open_timeout     = options.open_timeout or DEFAULT_OPEN_TIMEOUT,
        search_timeout   = options.search_timeout or DEFAULT_SEARCH_TIMEOUT,
        click_delay_min  = options.click_delay_min or DEFAULT_CLICK_DELAY_MIN,
        click_delay_max  = options.click_delay_max or DEFAULT_CLICK_DELAY_MAX,
        max_pages        = options.max_pages or DEFAULT_MAX_PAGES,
        post_click_delay = options.post_click_delay or DEFAULT_POST_CLICK_DELAY,
    }

    target_name   = npc_name
    done_callback = callback
    item_slot     = slot
    phase         = "select"
    timer         = 0
    pages         = 0
    retries       = 0
    click_wait    = 0
    running       = true

    player.input.setSelectedSlot(slot)
    registerClientTick(ticker)
    return true
end

--- Cancel the current call: close the GUI and report false.
--- @return boolean cancelled
function abiphone.cancel()
    if not running then return false end
    finish(false, true)
    return true
end

--- @return boolean
function abiphone.isRunning()
    return running
end

return abiphone