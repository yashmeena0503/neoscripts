-- farming.lua
local notifications = require("notifications.lua")
local pest_fly = require("pest_fly.lua")
local seller = require("sell_all.lua")
local loadout_switcher = require("loadout_switcher")
local abiphone = require("abiphone")
local player = require("player")
local creator = require("creator")
local json = require("json")
local world = require("world")
local crafter = require("crafter")
local invUtils = require("inventory_utils")
local keys = require("keys")
local trades_seller = require("trades_seller")
local smarrtieUtils = require("smarrtieUtils")
local imgui = require("imgui")
local hypixel_player = require("hypixel-player")
local pests_data = require("pest_data", true)
local files = require("files", true)

local scriptEnabled = false

pest_fly.setState("Stop")

function readAll(file)
    local f, err = io.open(file, "r")
    if not f then
        print("Error opening file: " .. (err or "unknown"))
        return nil
    end
    local content = f:read("*a")
    f:close()
    return content
end

local config_path = "config/neoscripts/scripts/data/farming.json"
local icon = ".\\config\\neoscripts\\scripts\\images\\logo.png"
local statistics_path = "config/neoscripts/scripts/data/farming_statistics.json"

local config_raw = readAll(config_path)
local config = json.parse(config_raw)

local statistics_raw = readAll(statistics_path)
local statistics = json.parse(statistics_raw)

print(type(statistics))
if statistics == nil or statistics == {} or type(statistics) == "string" then
	statistics = {
		used_sprays = 0,
		usage_time = 0,
		killed_pests = 0,
		called_philip = 0
	}
end
if statistics.used_sprays == nil then statistics.used_sprays = 0 end
if statistics.usage_time == nil then statistics.usage_time = 0 end
if statistics.killed_pests == nil then statistics.killed_pests = 0 end
if statistics.called_philip == nil then statistics.called_philip = 0 end

local statsSessionStart = nil     -- os.time() когда включили макрос (nil если выключен)
local lastStatsKilled = 0         -- cachedPestsKilled на момент последнего flush
local statsSaveTick = 0
local STATS_SAVE_INTERVAL = 20   -- 30 сек @ 20 TPS


local function saveStatistics()
	local jsonstr = json.encode(statistics, true)
	files.writeFile(statistics_path, jsonstr)
end

local function flushStats()
    -- Накопить usage_time с последнего flush
    if statsSessionStart then
        local now = os.time()
        local delta = now - statsSessionStart
        if delta > 0 then
            statistics.usage_time = (statistics.usage_time or 0) + delta
        end
        statsSessionStart = now
    end

    -- Накопить killed_pests с последнего flush
    local curKilled = pest_fly.getPestsKilled()
    if curKilled > lastStatsKilled then
        statistics.killed_pests = (statistics.killed_pests or 0) + (curKilled - lastStatsKilled)
        lastStatsKilled = curKilled
    end

    saveStatistics()
end

saveStatistics()


config.mode = config.mode:upper()

if config.warp and not config.warps then
    config.warps = { config.warp }
    config.warp = nil
end
if config.start and not config.starts then
    config.starts = { config.start }
    config.start = nil
end
if not config.warps then config.warps = {} end
if not config.starts then config.starts = {} end
if not config.spray_type then config.spray_type = "Auto" end
if config.auto_locust_larva == nil then config.auto_locust_larva = false end
if config.tracker == nil then config.tracker = false end
if config.philip_call_method ~= "abiphone" then config.philip_call_method = "command" end
pest_fly.setTrackerEnabled(config.tracker)


if not config.humanizer then
    config.humanizer = {
        enabled = false,
        left_to_right_min = 100,
        left_to_right_max = 300,
        right_to_left_min = 100,
        right_to_left_max = 300,
    }
end

local function isAtAnyPoint(pos, points)
    if not points then return false end
    for _, p in ipairs(points) do
        if math.floor(pos.x) == math.floor(p.x) and math.floor(pos.z) == math.floor(p.z) then
            return true
        end
    end
    return false
end

local last_pos = nil
local time_between_updates = 0.02

local state = "left"
local state2 = "Farming"
local stopped = false
local teleported = false
local sethomeWaitTarget = 0
local sethomeSent = false
local savedState = "left"
local raftTeleportInProgress = false

local macroStartTime = os.time()
local totalMacroTime = 0

local spray_check_tick = 0
local spraying = false
local spray_slot = nil
local spray_timer = 0
local spray_type = nil

-- === NEW: подготовка Sprayonator (открытие GUI + выбор типа) ===
local spray_prep_phase = nil      -- nil | "opening" | "selecting" | "closing"
local spray_prep_timer = 0
local spray_target_type = nil     -- "Dung" / "Honey Jar" / ...
local current_spray_type = nil    -- последнее успешно выставленное значение (кэ
local spray_cooldown_ticks = 0     -- пауза после использования (регистрация на сервере)
local spray_post_use_pending = false
local spray_empty_attempts = 0     -- подряд неудачных попыток (спрейонатор пуст)

-- === Locust Larva ===
local locust_larva_phase = nil    -- nil | "select" | "use" | "wait"
local locust_larva_slot = nil
local locust_larva_timer = 0
local locust_larva_retries = 0

local bonus_check_tick = 0
local philip_called = false
local philip_call_cooldown = 0
local philip_wait_ticks = 0
local philip_manual_calling = false
local philip_no_abiphone_warned = false
local philip_restore_slot = 0 -- ticks left to switch back to slot 0 after a manual Philip call
local cooldown_check_tick = 0
local pest_spawn_timer = 0
local pest_count_before_spawn = 0
local spawning_loadout_equipped = false
local spawning_equip_time = 0
local spawning_cooldown_last = nil
local triggered_2m_this_cycle = false
local last_cooldown_sec = nil
local start_detected = false
local last_state2 = nil

-- cache hot-path objects
local cachedTab = nil
local cachedAlivePests = 0
local cachedPestsKilled = 0
local gcTick = 0
local stateHistoryStart = 1

local function swithDirection()
    if state == "left" then
        state = "right"
    else
        state = "left"
    end
end

-- Humanizer state
local pendingDirectionSwitch = nil

local function removeMinecraftColors(str)
    return string.gsub(str or "", "§[0-9a-fk-or]", "")
end

local function requestDirectionSwitch()
    if config.humanizer and config.humanizer.enabled then
        if pendingDirectionSwitch then return end

        local targetState = (state == "left") and "right" or "left"
        local minMs, maxMs
        if state == "left" then
            minMs = config.humanizer.left_to_right_min or 100
            maxMs = config.humanizer.left_to_right_max or 300
        else
            minMs = config.humanizer.right_to_left_min or 100
            maxMs = config.humanizer.right_to_left_max or 300
        end
        if maxMs < minMs then maxMs = minMs end

        local delayMs = minMs + math.random() * (maxMs - minMs)
        local delayTicks = math.max(1, math.floor(delayMs / 50 + 0.5)) -- ~20 TPS
        pendingDirectionSwitch = { targetState = targetState, ticksLeft = delayTicks }
    else
        swithDirection()
    end
end

local function processPendingDirectionSwitch()
    if not pendingDirectionSwitch then return end
    pendingDirectionSwitch.ticksLeft = pendingDirectionSwitch.ticksLeft - 1
    if pendingDirectionSwitch.ticksLeft <= 0 then
        if state ~= pendingDirectionSwitch.targetState then
            state = pendingDirectionSwitch.targetState
        end
        pendingDirectionSwitch = nil
        last_pos = nil  -- критично: блокирует повторное срабатывание в этом же тике
    end
end

local function getDirectionVector(yaw)
    local yawRad = math.rad(yaw)
    local dx = -math.sin(yawRad)
    local dz = math.cos(yawRad)
    return dx, dz
end

--- Блок ПЕРЕД игроком
function getBlockInFront(x, y, z, yaw, distance)
    distance = distance or 1
    local dx, dz = getDirectionVector(yaw)

    return math.floor(x + dx * distance),
        math.floor(y + 0.3),
        math.floor(z + dz * distance)
end

local function showWarning(title, message)
    notifications.snowNotifyWithIcon(title, message, icon)
    --player.addToast(title, message, 15000)
    player.addMessage("§c[Failsafe] " .. message)
    local pos = player.getPosition()
	if pos then
		world.playSound(pos.x, pos.y, pos.z, "minecraft:block.anvil.place", 100, 1)
	end
end

--- Блок ПОЗАДИ игрока
function getBlockBehind(x, y, z, yaw, distance)
    distance = distance or 1
    local dx, dz = getDirectionVector(yaw)

    -- Вычитаем вектор, чтобы уйти назад
    return math.floor(x - dx * distance),
        math.floor(y + 0.3),
        math.floor(z - dz * distance)
end

local function isAllowPhilipCall(item)
	if not item or not item.lore then return false end
    for _, line in ipairs(item.lore) do
        local clean = removeMinecraftColors(line or "")
        if clean:find("Vacuum Bag") then
            local raw = clean:match("Vacuum Bag:%s*([%d]+[%d%.,]*[%d])%s*Pests")
				or clean:match("Vacuum Bag:%s*(%d+)%s*Pests")
			if not raw then return nil end
			-- Убираем все разделители тысяч
			local num = raw:gsub("[%.,]", "")
			return tonumber(num)
        end
    end
    return 0
end

local function isAllowSwitchDirection()
    if last_pos ~= nil then
        local pos = player.getPosition()
        local dx = pos.x - last_pos.x
        local dy = pos.y - last_pos.y
        local dz = pos.z - last_pos.z

        local speed_x = dx / time_between_updates
        local speed_y = dy / time_between_updates
        local speed_z = dz / time_between_updates

        local total_speed = math.sqrt(speed_x * speed_x + speed_y * speed_y + speed_z * speed_z)

        -- 1. Проверяем низкую скорость (меньше или равно 0.4)
        if total_speed <= 0.4 then
            local rot = player.getRotation()

            -- Получаем координаты блоков спереди и сзади
            local x_front, y_front, z_front = getBlockInFront(pos.x, pos.y, pos.z, rot.yaw)
            local x_back, y_back, z_back = getBlockBehind(pos.x, pos.y, pos.z, rot.yaw)

            local block_front = world.getBlock(x_front, y_front, z_front)
            local block_back = world.getBlock(x_back, y_back, z_back)

            -- 2. Проверяем, что блоки спереди И сзади являются водой или воздухом
            local frontIsWaterOrAir = (block_front and (block_front.identifier:find("water") or block_front.identifier:find("air")))
            local backIsWaterOrAir = (block_back and (block_back.identifier:find("water") or block_back.identifier:find("air")))
            if frontIsWaterOrAir or backIsWaterOrAir then
                return true
            elseif start_detected then
                return true
            end
        end
    end
    return false
end

local function isAllowForward()
    local pos = player.getPosition()

    -- 1. Проверяем пройденную дистанцию с момента предыдущей проверки
    if lastPos then
        local dx = pos.x - lastPos.x
        local dz = pos.z - lastPos.z
        local distance = math.sqrt(dx * dx + dz * dz)

        lastPos = { x = pos.x, y = pos.y, z = pos.z } -- Обновляем координаты для следующего вызова

        if distance > 0.4 then
            return false
        end
    else
        -- Инициализируем позицию при самом первом вызове функции
        lastPos = { x = pos.x, y = pos.y, z = pos.z }
    end

    local rot = player.getRotation()

    -- Получаем координаты блоков спереди и сзади
    local x_front, y_front, z_front = getBlockInFront(pos.x, pos.y, pos.z, rot.yaw)
    local x_back, y_back, z_back = getBlockBehind(pos.x, pos.y, pos.z, rot.yaw)

    local block_front = world.getBlock(x_front, y_front, z_front)
    local block_back = world.getBlock(x_back, y_back, z_back)

    -- 2. Проверяем, что блоки спереди И сзади являются водой или воздухом
    local frontIsWaterOrAir = (block_front and (block_front.identifier:find("water") or block_front.identifier:find("air")))
    local backIsWaterOrAir = (block_back and (block_back.identifier:find("water") or block_back.identifier:find("air")))
    if frontIsWaterOrAir or backIsWaterOrAir then
        return true
    end
    return false
end

local cycleCount = 0
local maxCycles = 10
local wasScreenOpen = false
local initialDirectionSwitched = false

local craftStartTick = nil
local craftTimeoutTicks = 40
local isCrafting = false

local function findStacks(id, blackList, countNeeded)
    local slots = {}
    for slot = 9, 45 do
        local item = player.inventory.getStack(slot)
        if not item then goto continue end
        local exclude = blackList and item.display_name:find(blackList)
        if item.skyblock_id == id and not exclude and item.count >= 64 then
            slots[#slots + 1] = slot
            if #slots >= countNeeded then
                break
            end
        end
        ::continue::
    end
    return slots
end

local function findNPCItems()
    local slots = {}
    for slot = 9, 45 do
        local item = player.inventory.getStack(slot)
        if not item then goto continue end
        if config.auto_sell.npc.vinyl then
            if item.skyblock_id:find("VINYL") or item.skyblock_id:find("CHIRPING_STEREO") or item.display_name:find("Vinyl") then
                slots[#slots + 1] = slot
            end
        end
        if config.auto_sell.npc.dung then
            if item.skyblock_id:find("DUNG") or item.display_name:find("Dung") then
                slots[#slots + 1] = slot
            end
        end
        if config.auto_sell.npc.compost then
            if item.skyblock_id:find("COMPOST") or item.display_name:find("Compost") then
                slots[#slots + 1] = slot
            end
        end
        -- Resources
        if config.auto_sell.npc.resources.melon then
            if item.skyblock_id:find("ENCHANTED_MELON") or item.skyblock_id:find("ENCHANTED_MELON_BLOCK") then
                slots[#slots + 1] = slot
            end
        end
        if config.auto_sell.npc.resources.pumpkin then
            if item.skyblock_id:find("ENCHANTED_PUMPKIN") or item.skyblock_id:find("POLISHED_PUMPKIN") then
                slots[#slots + 1] = slot
            end
        end
        if config.auto_sell.npc.resources.cactus then
            if item.skyblock_id:find("ENCHANTED_CACTUS_GREEN") or item.skyblock_id:find("ENCHANTED_CACTUS") then
                slots[#slots + 1] = slot
            end
        end
        if config.auto_sell.npc.resources.potato then
            if item.skyblock_id == "ENCHANTED_POTATO" or item.skyblock_id == "ENCHANTED_BAKED_POTATO" then
                slots[#slots + 1] = slot
            end
        end
        if config.auto_sell.npc.resources.sugar then
            if item.skyblock_id == "ENCHANTED_SUGAR" or item.skyblock_id == "ENCHANTED_SUGAR_CANE" then
                slots[#slots + 1] = slot
            end
        end
        if config.auto_sell.npc.resources.wheat then
            if item.skyblock_id == "ENCHANTED_WHEAT" or item.skyblock_id == "ENCHANTED_HAY_BALE" then
                slots[#slots + 1] = slot
            end
        end
        if config.auto_sell.npc.resources.carrot then
            if item.skyblock_id == "ENCHANTED_CARROT" or item.skyblock_id == "ENCHANTED_GOLDEN_CARROT" then
                slots[#slots + 1] = slot
            end
        end
        if config.auto_sell.npc.resources.cocoa then
            if item.skyblock_id == "ENCHANTED_COCOA" or item.skyblock_id == "ENCHANTED_COOKIE" then
                slots[#slots + 1] = slot
            end
        end
        if config.auto_sell.npc.resources.rose then
            if item.skyblock_id == "ENCHANTED_WILD_ROSE" or item.skyblock_id == "COMPACTED_WILD_ROSE" then
                slots[#slots + 1] = slot
            end
        end
        if config.auto_sell.npc.resources.sunflower then
            if item.skyblock_id == "ENCHANTED_SUNFLOWER" or item.skyblock_id == "COMPACTED_SUNFLOWER" then
                slots[#slots + 1] = slot
            end
        end
        if config.auto_sell.npc.resources.moonflower then
            if item.skyblock_id == "ENCHANTED_MOONFLOWER" or item.skyblock_id == "COMPACTEDMOONFLOWER" then
                slots[#slots + 1] = slot
            end
        end
        if config.auto_sell.npc.resources.mushroom then
            if item.skyblock_id == "ENCHANTED_RED_MUSHROOM" or item.skyblock_id == "ENCHANTED_HUGE_MUSHROOM_2" or item.skyblock_id == "ENCHANTED_HUGE_MUSHROOM_1" or item.skyblock_id == "ENCHANTED_BROWN_MUSHROOM" then
                slots[#slots + 1] = slot
            end
        end
        if config.auto_sell.npc.overclocker then
            if item.skyblock_id == "OVERCLOCKER_3000" then
                slots[#slots + 1] = slot
            end
        end
        if config.auto_sell.npc.honey then
            if item.skyblock_id == "HONEY_JAR" then
                slots[#slots + 1] = slot
            end
        end
        if config.auto_sell.npc.rare_crops.cropie then
            if item.skyblock_id == "CROPIE" then
                slots[#slots + 1] = slot
            end
        end
        if config.auto_sell.npc.rare_crops.squash then
            if item.skyblock_id == "SQUASH" then
                slots[#slots + 1] = slot
            end
        end
        if config.auto_sell.npc.rare_crops.fermento then
            if item.skyblock_id == "FERMENTO" or item.skyblock_id == "CONDENSED_FERMENTO" then
                slots[#slots + 1] = slot
            end
        end
        if config.auto_sell.npc.rare_crops.helianthus then
            if item.skyblock_id == "HELIANTHUS" or item.skyblock_id == "CONDENSED_HELIANTHUS" then
                slots[#slots + 1] = slot
            end
        end
        if config.auto_sell.npc.chips then
            if item.skyblock_id:find("GARDEN_CHIP") then
                slots[#slots + 1] = slot
            end
        end
        if config.auto_sell.npc.plant_matter then
            if item.skyblock_id:find("PLANT_MATTER") then
                slots[#slots + 1] = slot
            end
        end
		if config.auto_sell.npc.jelly then
            if item.skyblock_id:find("JELLY") then
                slots[#slots + 1] = slot
            end
        end
		if config.auto_sell.npc.tool_exp_capsule then
            if item.skyblock_id:find("TOOL_EXP_CAPSULE") then
                slots[#slots + 1] = slot
            end
        end
		if config.auto_sell.npc.bookworm then
            if item.skyblock_id:find("BOOKWORM_BOOK") then
                slots[#slots + 1] = slot
            end
        end
		if config.auto_sell.npc.beady_eyes then
            if item.skyblock_id:find("BEADY_EYES") then
                slots[#slots + 1] = slot
            end
        end
		if config.auto_sell.npc.mantid_claw then
            if item.skyblock_id:find("MANTID_CLAW") then
                slots[#slots + 1] = slot
            end
        end
        ::continue::
    end
    return slots
end

local function craftItem(slots, onComplete, onTimeout)
    if #slots < 1 then
        return false
    end

    player.sendCommand("/craft")

    local task = {}
    for i = 1, #slots do
        task[i] = { from = slots[i], to = i }
    end

    isCrafting = true
    craftStartTick = os.clock()

    crafter.craftFromSlots(task, 4, 1, function()
        isCrafting = false
        if onComplete then onComplete() end
    end, function()
        isCrafting = false
        if onTimeout then onTimeout() end
    end)
    return true
end

local function run()
    if cycleCount >= maxCycles then
        player.addMessage("Crafting complete! Cycles: " .. cycleCount)
        player.inventory.closeScreen()
        cycleCount = 0
        return
    end

    local canCraftEncPumpkin = findStacks("ENCHANTED_PUMPKIN", nil, 5)
    local canCraftPumpkin = findStacks("PUMPKIN", nil, 5)

    local canCraftEncMelons = findStacks("ENCHANTED_MELON", nil, 5)
    local canCraftMelons = findStacks("MELON", nil, 5)

    local canCraftEncPotato = findStacks("ENCHANTED_POTATO", nil, 5)
    local canCraftPotato = findStacks("POTATO", nil, 5)

    local canCraftEncCarrot = findStacks("ENCHANTED_CARROT", nil, 5)
    local canCraftCarrot = findStacks("CARROT_ITEM", nil, 5)

    local canCraftEncWheat = findStacks("ENCHANTED_WHEAT", nil, 5)
    local canCraftWheat = findStacks("WHEAT", nil, 5)

    local canCraftEncSeeds = findStacks("ENCHANTED_SEEDS", nil, 5)
    local canCraftSeeds = findStacks("SEEDS", nil, 5)

    if #canCraftEncMelons >= 5 then
        cycleCount = cycleCount + 1
        craftItem(canCraftEncMelons, function()
            run()
        end, function()
            player.inventory.closeScreen()
        end)
    elseif #canCraftMelons >= 5 then
        cycleCount = cycleCount + 1
        craftItem(canCraftMelons, function()
            run()
        end, function()
            player.inventory.closeScreen()
        end)
    elseif #canCraftEncPumpkin >= 5 then
        cycleCount = cycleCount + 1
        craftItem(canCraftEncPumpkin, function()
            run()
        end, function()
            player.inventory.closeScreen()
        end)
    elseif #canCraftPumpkin >= 5 then
        cycleCount = cycleCount + 1
        craftItem(canCraftPumpkin, function()
            run()
        end, function()
            player.inventory.closeScreen()
        end)
    elseif #canCraftEncPotato >= 5 then
        cycleCount = cycleCount + 1
        craftItem(canCraftEncPotato, function()
            run()
        end, function()
            player.inventory.closeScreen()
        end)
    elseif #canCraftPotato >= 5 then
        cycleCount = cycleCount + 1
        craftItem(canCraftPotato, function()
            run()
        end, function()
            player.inventory.closeScreen()
        end)
    elseif #canCraftEncCarrot >= 5 then
        cycleCount = cycleCount + 1
        craftItem(canCraftEncCarrot, function()
            run()
        end, function()
            player.inventory.closeScreen()
        end)
    elseif #canCraftCarrot >= 5 then
        cycleCount = cycleCount + 1
        craftItem(canCraftCarrot, function()
            run()
        end, function()
            player.inventory.closeScreen()
        end)
    elseif #canCraftEncWheat >= 5 then
        cycleCount = cycleCount + 1
        craftItem(canCraftEncWheat, function()
            run()
        end, function()
            player.inventory.closeScreen()
        end)
    elseif #canCraftWheat >= 5 then
        cycleCount = cycleCount + 1
        craftItem(canCraftWheat, function()
            run()
        end, function()
            player.inventory.closeScreen()
        end)
    elseif #canCraftEncSeeds >= 5 then
        cycleCount = cycleCount + 1
        craftItem(canCraftEncSeeds, function()
            run()
        end, function()
            player.inventory.closeScreen()
        end)
    elseif #canCraftSeeds >= 5 then
        cycleCount = cycleCount + 1
        craftItem(canCraftSeeds, function()
            run()
        end, function()
            player.inventory.closeScreen()
        end)
    else
        --player.addMessage("§7[§6Hypixel Cry§7] §6No more items to craft! Cycles: " .. cycleCount)
        player.inventory.closeScreen()
        cycleCount = 0
    end
end

registerClientTick(function()
    if isCrafting and player.inventory.isAnyScreenOpened() then
        local elapsedTicks = (os.clock() - craftStartTick) * 10
        if elapsedTicks >= craftTimeoutTicks then
            isCrafting = false
            --player.addMessage("§7[§6Hypixel Cry§7] §сCraft timeout! Closing inventory.")
            player.inventory.closeScreen()
            cycleCount = 0
        end
    end

    local screenOpen = player.inventory.isAnyScreenOpened()
    if wasScreenOpen and not screenOpen and scriptEnabled and state2 ~= "PestSpawn" and state2 ~= "PhilipCall" then
        if isAllowSwitchDirection() then
            requestDirectionSwitch()
        end
    end
    wasScreenOpen = screenOpen

    if not initialDirectionSwitched and scriptEnabled and start_detected then
        requestDirectionSwitch()
        initialDirectionSwitched = true
    end

end)


registerServerSideRotationEvent(function(yaw, pitch)
    if not scriptEnabled then return end
    if raftTeleportInProgress then return end
    if yaw and pitch and config.failsafes.rotation then
        if yaw ~= config.rotations.yaw and pitch ~= config.rotations.pitch then
            notifications.snowNotifyWithIcon("Farm Macro", "You got rotated!", icon)
            --player.addToast("Farm Macro", "You got rotated!", 15000)
            --player.addMessage("§c[Failsafe] Rotation detected!")
            pest_fly.setState("Stop")
        end
    end
end)

local timer = 0
local tickForward = 0
local lastLagTimestamp = 0
local lagStartTime = 0
local stateHistory = {}

local breakOrder = {}
local regrowOrder = {}
local breakedBlocks = 0

registerServerSideTeleportEvent(function(x, y, z)
    local expectedTeleport = raftTeleportInProgress
    raftTeleportInProgress = false
    regrowOrder = {}

    if not scriptEnabled then return end
    if expectedTeleport then return end

    -- Проверка: лагает ли сервер прямо сейчас или лагал менее 5 секунд назад
    local currentTPS = smarrtieUtils.getTPS()
    local timeSinceLastTick = smarrtieUtils.getTimeSinceLastTick()
    local isCurrentlyLagging = timeSinceLastTick >= 1.15 or currentTPS <= 18
    local timeSinceLastLag = os.clock() - lastLagTimestamp

    if x and y and z then
        if isAtAnyPoint({x=x, z=z}, config.warps) then
            return
        end
        if state2 == "Farming" then
            showWarning("Farn Macro", "You got teleported!")
            pest_fly.setState("Stop")
        end
    end
end)

local location = hypixel_player.getLocation()


registerWorldRenderer(function(context)
    if location:find("The Garden") or location:find("Plot") then
        for _, warp in ipairs(config.warps) do
            local box = creator.createBox(warp.x, warp.y + 1, warp.z, warp.x + 1,
                warp.y + 2, warp.z + 1)
            context.renderFilled(box, 255, 85, 85, 140, true)
            context.renderText(warp.x + 0.5, warp.y + 2.5, warp.z + 0.5, "End", 1, 255, 0, 0, true)
        end
        for _, start in ipairs(config.starts) do
            local box2 = creator.createBox(start.x, start.y + 1, start.z, start.x + 1,
                start.y + 2, start.z + 1)
            context.renderFilled(box2, 85, 255, 85, 140, true)
            context.renderText(start.x + 0.5, start.y + 2.5, start.z + 0.5, "Start", 1, 85, 255, 85, true)
        end
    end
end)

local function dirDisplayName(dir)
    local names = {
        back = "Back",
        left = "Left",
        right = "Right",
        forward = "Forward",
        ["back+left"] = "Back+Left",
        ["back+right"] = "Back+Right",
        ["forward+left"] = "Forward+Left",
        ["forward+right"] = "Forward+Right",
    }
    return names[dir] or "Back"
end

local function philipMethodDisplayName(method)
    if method == "abiphone" then return "Abiphone (manual)" end
    return "/call command"
end

local function dirHudName(dir)
    local names = {
        back = "↓ Back",
        left = "← Left",
        right = "→ Right",
        forward = "↑ Forward",
        ["back+left"] = "↙ Back+Left",
        ["back+right"] = "↘ Back+Right",
        ["forward+left"] = "↖ Forward+Left",
        ["forward+right"] = "↗ Forward+Right",
    }
    return names[dir] or "↓ Back"
end

local function hudDirString()
	if state2 == "ReturnToStart" then
		return dirHudName(config.return_direction or "back")
    elseif state == "left" then
        return "← Left"
    elseif state == "right" then
        if config.mode == "A-S" or config.mode == "D-S" then
            return "↓ Back"
        else
            return "→ Right"
        end
    end
    return "-"
end

register2DRenderer(function(context)
    if not scriptEnabled then return end

    local scale = context.getWindowScale()

    local elapsed = totalMacroTime
    if macroStartTime then
        elapsed = elapsed + (os.time() - macroStartTime)
    end

    local hours = math.floor(elapsed / 3600)
    local minutes = math.floor((elapsed % 3600) / 60)
    local seconds = elapsed % 60
    local timeStr = string.format("%02d:%02d:%02d", hours, minutes, seconds)
    if hours == 0 then
        timeStr = string.format("%02d:%02d", minutes, seconds)
        if minutes == 0 then
            timeStr = string.format("%02d", seconds)
        end
    end

    local dirColor = state == "left" and "§b" or "§d"
    local alive = cachedAlivePests
    local killed = cachedPestsKilled

    local title = "§6Farm Macro §7| " .. dirColor .. hudDirString()
    local status = "§7⏱ " .. timeStr .. "  §cPests: §f" .. killed .. " §7(§a" .. alive .. "§7)"

    local w1 = context.getTextWidth(title)
    local w2 = context.getTextWidth(status)
    local maxW = w1 > w2 and w1 or w2

    local x = (scale.width - maxW) / 2
    local y = scale.height / 2 + 15

    context.renderText(x, y, title, 0, 0, 0, 255, true, 1)
    context.renderText(x, y + 12, status, 0, 0, 0, 255, true, 1)
end)

local block_crops = {
    ["minecraft:melon"] = true,
    ["minecraft:carved_pumpkin"] = true,
    ["minecraft:rose_bush"] = true,
    ["minecraft:lilac"] = true,
    ["minecraft:sunflower"] = true,
    ["minecraft:sugar_cane"] = true,
    ["minecraft:red_mushroom"] = true,
    ["minecraft:brown_mushroom"] = true,
}

local normal_crops = {
    ["minecraft:cocoa"] = true,
    ["minecraft:wheat"] = true,
    ["minecraft:carrots"] = true,
    ["minecraft:potatoes"] = true,
}

local function isCrop(block)
    return block_crops[block.identifier] or normal_crops[block.identifier] or false
end

local function isNormalCrop(block)
    return normal_crops[block.identifier] or false
end

local function getVisitorsFromTab(tab)
    if tab.body then
        for _, line in ipairs(tab.body) do
            local rmline = removeMinecraftColors(line)
            if rmline then
                local vis = string.match(rmline, "Visitors: %((%d+)%)")
                if vis then
                    visitors = tonumber(vis)
                    break
                end
            end
        end
    end
end

local input = player.input

local function random_double(min, max)
    return math.random() * (max - min) + min
end

local function afterHedgehog()
    pest_fly.setTeleportCallback(function()
        sethomeSent = false
        if config.pest_hunting_mode then
            raftTeleportInProgress = true
            --player.sendCommand("/home")
			player.input.setSelectedSlot(0)

            timer = 0
            state2 = "HomeWait"
        else
            if config.auto_loadout_swap.enabled and config.auto_loadout_swap.farming_enabled ~= false then
                pest_fly.setState("Pet eq")
                spawning_loadout_equipped = false
                loadout_switcher.equipLoadout(config.auto_loadout_swap.farming_loadout, function()
                    pest_fly.setState("Stop")
                end, 7, 18)
            end
            state = savedState
            state2 = "Farming"
        end
		spawning_loadout_equipped = false
		spawning_cooldown_last = nil
    end)
    if config.pest_hunting_mode and not sethomeSent then
        sethomeSent = true
        player.sendCommand("/sethome")
        state2 = "SethomeWait"
        sethomeWaitTarget = math.random(5, 9)
        pest_fly.setState("Stop")
        notifications.snowNotifyWithIcon("Farm Macro", "Set home, waiting...", icon)
    elseif config.pest_hunting_mode then
        return
    else
        raftTeleportInProgress = true
        pest_fly.setState("Teleport")
        pest_fly.setFlyHeight(random_double(config.flying.min_height, config.flying.max_height))
        notifications.snowNotifyWithIcon("Farm Macro", "Start killing shiters!", icon)
    end
    timer = 0
end

local function afterSell()
    pest_fly.setState("Pet eq")
    if config.auto_loadout_swap.enabled and config.auto_loadout_swap.killing_enabled ~= false then
        loadout_switcher.equipLoadout(config.auto_loadout_swap.killing_loadout, function()
            spawning_loadout_equipped = false
            afterHedgehog()
        end, 7, 18)
    else
        afterHedgehog()
    end
end

local function sellNPC()
    local slots = findNPCItems()
    if #slots == 0 then
        afterSell()
        return
    end

    player.sendCommand("/trades")
    trades_seller.sell(slots, 5, function()
        player.inventory.closeScreen()
        afterSell()
    end, function()
        player.inventory.closeScreen()
        afterSell()
    end)
end

local function simulateBlockBreak()
    if not player.inventory.isAnyScreenOpened() and not player.input.isPressedAttack() then
        local raycastResult = player.raycast(4.5)
        if raycastResult.type == "block" then
            local block = world.getBlock(raycastResult.blockPos)
            if isCrop(block) then
                if #breakOrder > 200 then breakOrder = {} end
                table.insert(breakOrder, raycastResult.blockPos)
                -- Проверяем, нет ли уже этого блока в списке на отслеживание
                local exists = false
                for _, entry in ipairs(regrowOrder) do
                    if entry.pos.x == raycastResult.blockPos.x and entry.pos.y == raycastResult.blockPos.y and entry.pos.z == raycastResult.blockPos.z then
                        exists = true
                        break
                    end
                end
                if not exists then
                    table.insert(regrowOrder, { pos = raycastResult.blockPos, time = os.time() })
                end
            end
            player.input.mineBlock()
            player.swingHand()
        end
    end
end

local function saveConfig()
    local file = io.open(config_path, "w")
    if file then
        file:write(json.stringify(config, true))
        file:close()
    end
end

local function countLocustLarvaInHotbar()
    local total = 0
    for slot = 1, 9 do
        local item = player.inventory.getStack(slot)
        if item and item.skyblock_id == "LOCUST_LARVA" then
            total = total + (item.count or 1)
        end
    end
    return total
end

local function findLocustLarvaSlot()
    for slot = 1, 9 do
        local item = player.inventory.getStack(slot)
        if item and item.skyblock_id == "LOCUST_LARVA" and (item.count or 1) >= 1 then
            return slot
        end
    end
    return nil
end


registerKeyEvent(function(key, action)
    if key == keys.KEY_GRAVE_ACCENT and action == "Press" then
        scriptEnabled = not scriptEnabled
        if scriptEnabled then
            regrowOrder = {}
			pendingDirectionSwitch = nil
			last_cooldown_sec = 700
			pest_fly.setTrackerEnabled(config.tracker)

            player.addMessage("§6[Status] Farming macro enabled!")
            pest_fly.setState("Stop")
            state2 = "Farming"
			-- === stats: старт сессии ===
            statsSessionStart = os.time()
            lastStatsKilled = pest_fly.getPestsKilled()
            statsSaveTick = 0
			if config.auto_locust_larva and countLocustLarvaInHotbar() < 1 then
                notifications.snowNotifyWithIcon("Farm Macro", "No Locust Larva in hotbar!", icon)
                player.addMessage("§c[Farm Macro] No Locust Larva in hotbar!")
            end
        else
			spawning_loadout_equipped = false
			spawning_cooldown_last = nil
			spawning_equip_time = 0
			
			pest_fly.setTrackerEnabled(false)
            regrowOrder = {}
			pendingDirectionSwitch = nil
            player.addMessage("§6[Status] Farming macro disabled!")
            spawning_loadout_equipped = false
            input.setPressedRight(false)
            input.setPressedLeft(false)
            input.setPressedForward(false)
            input.setPressedBack(false)
            input.setPressedAttack(false)
            input.setPressedSneak(false)
            input.setPressedUse(false)
            pest_fly.setState("Stop")
            state2 = "Stop"
			-- === NEW ===
			spray_prep_phase = nil
			spray_prep_timer = 0
			spray_target_type = nil
			spraying = false
			spray_timer = 0
			spray_slot = nil
			spray_cooldown_ticks = 0
			spray_post_use_pending = false
			spray_empty_attempts = 0
			
			locust_larva_phase = nil
			locust_larva_slot = nil
			locust_larva_timer = 0
			locust_larva_retries = 0
			
			flushStats()
            statsSessionStart = nil
		end
    end
end)

local function getSprayFromTab(tab)
    if tab.body then
        for _, line in pairs(tab.body) do
            local rmline = removeMinecraftColors(line)
            if rmline then
                local spray = string.match(rmline, "Spray: (.+)")
                if spray then
                    return spray
                end
            end
        end
    end
    return nil
end

local SPRAY_ITEM_MATCH = {
    ["Dung"]         = { id = "DUNG",         name = "Dung" },
    ["Honey Jar"]    = { id = "HONEY_JAR",    name = "Honey Jar" },
    ["Plant Matter"] = { id = "PLANT_MATTER", name = "Plant Matter" },
    ["Tasty Cheese"] = { id = "CHEESE",       name = "Tasty Cheese" }, -- ловит TASTY_CHEESE
    ["Compost"]      = { id = "COMPOST",      name = "Compost" },
    ["Jelly"]        = { id = "JELLY",        name = "Jelly" },
}

local function countSprayInInventory(sprayName)
    local match = SPRAY_ITEM_MATCH[sprayName]
    if not match then return 0 end

    local total = 0
    for slot = 0, 45 do
        local item = player.inventory.getStack(slot)
        if item then
            local byId = item.skyblock_id and item.skyblock_id:find(match.id)
            local byName = item.display_name and item.display_name:find(match.name)
            if byId or byName then
                total = total + (item.count or 1)
            end
        end
    end
    return total
end

-- Определяем целевой тип спрея: фикс из конфига или Auto
local function determineTargetSpray()
    if config.spray_type and config.spray_type ~= "Auto" then
        if countSprayInInventory(config.spray_type) == 0 then
            return nil
        end
        return config.spray_type
    end

    -- Auto: кандидаты по пестикам со вкладки
    local candidateSprays = {}
    if cachedTab and cachedTab.body then
        for _, line in ipairs(cachedTab.body) do
            local rmline = removeMinecraftColors(line)
            if rmline then
                for pestName, sprayType in pairs(pests_data.PESTS_SPRAY) do
                    if sprayType ~= "" then
                        local pattern = "%f[%a]" .. pestName .. "%f[%A]"
                        if rmline:find(pattern) then
                            candidateSprays[sprayType] = true
                        end
                    end
                end
            end
        end
    end

    -- Если пестиков на tab нет — считаем кандидатами все доступные спреи
    local hadCandidates = next(candidateSprays) ~= nil
    if not hadCandidates then
        for _, spray in ipairs(pests_data.SPRAY) do
            candidateSprays[spray] = true
        end
    end

    -- Среди кандидатов ищем с наименьшим количеством в инвентаре (> 0)
    local bestSpray, bestCount = nil, math.huge
    for sprayType in pairs(candidateSprays) do
        local count = countSprayInInventory(sprayType)
        if count > 0 and count < bestCount then
            bestSpray = sprayType
            bestCount = count
        end
    end

    -- Фоллбэк: у кандидатов в инвентаре пусто — берём наименьшее среди всех
    if not bestSpray then
        for _, sprayType in ipairs(pests_data.SPRAY) do
            local count = countSprayInInventory(sprayType)
            if count < bestCount then
                bestSpray = sprayType
                bestCount = count
            end
        end
    end

    -- === NEW: если в инвентаре вообще нет спрея — не пытаемся использовать ===
    if bestCount == 0 then
        return nil
    end

    return bestSpray
end

-- Ищем слот GUI Sprayonator по имени спрея
local function findSpraySlot(sprayName)
    if not sprayName then return nil end
    for slot, type_ in pairs(pests_data.SPRAY_TO_SLOTS) do
        if type_ == sprayName then
            return slot
        end
    end
    return nil
end

local function isSpraySelected(item)
    if not item or not item.lore then return false end
    for _, line in ipairs(item.lore) do
        local clean = removeMinecraftColors(line or "")
        if clean:find("SELECTED") then
            return true
        end
    end
    return false
end

local function getCooldownFromTab(tab)
    if tab.body then
        for _, line in pairs(tab.body) do
            local rmline = removeMinecraftColors(line)
            if rmline then
                local cd = string.match(rmline, "Cooldown: (.+)")
                if cd then
                    return cd
                end
            end
        end
    end
    return nil
end

local function findSprayonator()
    for slot = 1, 9 do
        local stack = player.inventory.getStack(slot)
		if stack and stack.skyblock_id == "SALTY_SPRAYONATOR" then
            return slot
        end
		if stack and stack.skyblock_id == "JUICY_SPRAYONATOR" then
            return slot
        end
        if stack and stack.skyblock_id == "SPRAYONATOR" then
            return slot
        end
    end
    return nil
end

local function parseCooldownToSeconds(str)
    local sec = string.match(str, "^(%d+)s$")
    if sec then
        return tonumber(sec)
    end

    local min, minSec = string.match(str, "^(%d+)m (%d+)s$")
    if min and minSec then
        return tonumber(min) * 60 + tonumber(minSec)
    end

    return nil
end

local function startPhilipCall()
    local method = config.philip_call_method or "command"
    if method ~= "abiphone" then
        player.sendCommand("/call philip")
        statistics.called_philip = statistics.called_philip + 1
        saveStatistics()
        return true
    end

    -- Manual call through the Abiphone: the item has to be in the hotbar
    if not invUtils.findItemInHotbar("ABIPHONE") then
        if not philip_no_abiphone_warned then
            philip_no_abiphone_warned = true
            player.addMessage("§c[Bonus] No Abiphone in hotbar - auto Philip call skipped")
        end
        return false
    end
    philip_no_abiphone_warned = false

    if player.inventory.isAnyScreenOpened() then return false end

    -- Don't interrupt an ongoing larva / spray cycle
    if locust_larva_phase or spray_prep_phase then return false end

    -- Release farming inputs and pause the macro while the phone GUI is used
    input.setPressedLeft(false)
    input.setPressedRight(false)
    input.setPressedForward(false)
    input.setPressedBack(false)
    input.setPressedAttack(false)
    input.setPressedUse(false)
    input.setPressedSneak(false)
    input.setPressedSprinting(false)
    philip_manual_calling = true
    state2 = "PhilipCall"

    local started = abiphone.call("Phillip", function(success)
        philip_manual_calling = false
        -- state2 stays "PhilipCall" until the slot is restored below
        last_state2 = "Farming"
        -- The Abiphone GUI closes with a delay: slot has to be restored when the screen is gone
        philip_restore_slot = 60
        if success then
            statistics.called_philip = statistics.called_philip + 1
            saveStatistics()
            player.addMessage("§a[Bonus] Called Philip via Abiphone")
        else
            player.addMessage("§c[Bonus] Abiphone call to Philip failed")
        end
    end)
    if not started then
        philip_manual_calling = false
        if state2 == "PhilipCall" then state2 = "Farming" end
        input.setSelectedSlot(0)
        last_state2 = "Farming"
        return false
    end
    return true
end

registerClientTickPre(function()
    location = hypixel_player.getLocation()
    if not scriptEnabled then return end
	processPendingDirectionSwitch()
    cachedTab = player.getTab()
    cachedAlivePests = pest_fly.getAlivePests()
    cachedPestsKilled = pest_fly.getPestsKilled()

    -- 2. Проверка Regrow (Failsafe)
    local regrownCount = 0
    local nowTime = os.time()
    local timeSinceLastLag = os.clock() - lastLagTimestamp

    for i = #regrowOrder, 1, -1 do
        local entry = regrowOrder[i]
        if nowTime - entry.time >= 5 then
            local block = world.getBlock(entry.pos)
            if block and isNormalCrop(block) and block.age > 0 then
                regrownCount = regrownCount + 1
            elseif block and isCrop(block) and not isNormalCrop(block) then
                regrownCount = regrownCount + 1
            end
            table.remove(regrowOrder, i)
        end
    end

    if regrownCount > 5 and config.failsafes.regrow then
        scriptEnabled = false
        spawning_loadout_equipped = false
        state2 = "Stop"
        pest_fly.setState("Stop")
        input.setPressedLeft(false)
        input.setPressedRight(false)
        input.setPressedAttack(false)
        showWarning("Farn Macro", "Regrow detected!")
        return
    end


    local pos = player.getPosition()
    if location and (location:find("The Garden") or location:find("Plot")) and pos then
        if state2 == "PestSpawn" then
            if not config.auto_loadout_swap.enabled or config.auto_loadout_swap.spawning_enabled == false then
                pest_spawn_timer = 0
                spawning_loadout_equipped = false
                state2 = "Farming"
            else
                pest_spawn_timer = pest_spawn_timer + 1
                if pest_spawn_timer == 1 then
                    input.setPressedRight(false)
                    input.setPressedLeft(false)
                    input.setPressedForward(false)
                    input.setPressedBack(false)
                    input.setPressedAttack(false)
                    input.setPressedUse(false)
                    input.setPressedSneak(false)
                    pest_fly.setState("Pet eq")
                    loadout_switcher.equipLoadout(config.auto_loadout_swap.spawning_loadout, function()
                        pest_fly.setState("Stop")
                        spawning_loadout_equipped = true
						spawning_equip_time = os.time()
						spawning_cooldown_last = nil
                        pest_spawn_timer = 0
                        cooldown_check_tick = -50
                        state2 = "Farming"
                    end, 7, 18)
                end
            end
        elseif pest_fly.getState() == "Stop" then
            if #breakOrder > 0 then
                local blockPos = breakOrder[1]
                local block = world.getBlock(blockPos)
                if not block or block.is_air then
                    breakedBlocks = breakedBlocks + 1
                    table.remove(breakOrder, 1)
                end
            end
            getVisitorsFromTab(cachedTab)
            if state2 == "WarpingDelay" then
                timer = timer + 1
                if timer > 8 then
                    lockFailsafe = true
                    state2 = "Selling"
                    pest_fly.setState("Selling")
                    input.setPressedAttack(false)
                    if config.auto_sell.bazar then
                        seller.startSellAll(sellNPC)
                    else
                        sellNPC()
                    end
                else
                    simulateBlockBreak()
                end
            elseif state2 == "WarpingDelayPest" then
                timer = timer + 1
                if timer > 8 then
                    state2 = "Selling"
                    pest_fly.setState("Selling")
                    input.setPressedAttack(false)
                    if config.auto_sell.bazar then
                        seller.startSellAll(sellNPC)
                    else
                        sellNPC()
                    end
                else
                    simulateBlockBreak()
                end
            elseif state2 == "SethomeWait" then
                timer = timer + 1
                if timer >= sethomeWaitTarget then
                    state2 = "Selling"
                    raftTeleportInProgress = true
                    pest_fly.setState("Teleport")
                    pest_fly.setFlyHeight(random_double(config.flying.min_height, config.flying.max_height))
                    notifications.snowNotifyWithIcon("Farm Macro", "Start killing shiters!", icon)
                end
            elseif state2 == "HomeWait" then
                timer = timer + 1
                if timer > 5 and player.isOnGround() then
                    input.setPressedSneak(false)
                    teleported = false
                    state = savedState
                    last_pos = nil
                    state2 = "Farming"

                    if config.auto_loadout_swap.enabled and config.auto_loadout_swap.farming_enabled ~= false then
                        pest_fly.setState("Pet eq")
						spawning_loadout_equipped = false
						spawning_cooldown_last = nil
                        loadout_switcher.equipLoadout(config.auto_loadout_swap.farming_loadout, function()
                            pest_fly.setState("Stop")
                            -- === larva start после смены лоадаута ===
                            if config.auto_locust_larva then
                                locust_larva_phase = "select"
                                locust_larva_timer = 0
                                locust_larva_retries = 0
                            end
                        end, 7, 18)
                    elseif config.auto_locust_larva then
                        -- === larva start сразу (лоадаут свап выключен) ===
                        locust_larva_phase = "select"
                        locust_larva_timer = 0
                        locust_larva_retries = 0
                    end

                    player.addMessage("§6[Status] Returned home, resuming farming")
                else
					input.setPressedSneak(true)
				end
                last_pos = pos
            elseif state2 == "ReturnToStart" then
                input.setPressedForward(false)
                input.setPressedLeft(false)
                input.setPressedRight(false)
                input.setPressedAttack(false)
                input.setPressedUse(false)
                input.setPressedSneak(false)
                input.setPressedBack(false)
                local dir = config.return_direction or "back"
                if dir:find("back") then input.setPressedBack(true) end
                if dir:find("forward") then input.setPressedForward(true) end
                if dir:find("left") then input.setPressedLeft(true) end
                if dir:find("right") then input.setPressedRight(true) end
                if isAtAnyPoint(pos, config.starts) then
                    input.setPressedForward(false)
                    input.setPressedBack(false)
                    input.setPressedLeft(false)
                    input.setPressedRight(false)
                    teleported = false
                    state = "left"
                    last_pos = nil
                    state2 = "Farming"
                    start_detected = true
                    player.addMessage("§6[Status] Returned to Start, cycling")
                end
                last_pos = pos
            elseif state2 == "Farming" then
                if last_state2 ~= "Farming" then
                    input.setSelectedSlot(0)
                end
				-- === Locust Larva (после Home) ===
                if locust_larva_phase then
                    input.setPressedRight(false)
                    input.setPressedLeft(false)
                    input.setPressedForward(false)
                    input.setPressedBack(false)
                    input.setPressedAttack(false)
                    input.setPressedSneak(false)
                    input.setPressedUse(false)
                    input.setPressedSprinting(false)

                    locust_larva_timer = locust_larva_timer + 1

                    if locust_larva_phase == "select" then
                        local total = countLocustLarvaInHotbar()
                        if total <= 1 then
                            -- Всё, оставили 1 штуку — выходим
                            locust_larva_phase = nil
                            locust_larva_timer = 0
                            locust_larva_retries = 0
                            input.setSelectedSlot(0)
                            last_state2 = "Farming"  -- важно: чтобы не сработал setSelectedSlot(0) сверху
                            player.addMessage("§a[Larva] Done. Left in hotbar: " .. total)
                        else
                            local slot = findLocustLarvaSlot()
                            if slot then
                                locust_larva_slot = slot
                                input.setSelectedSlot(slot)  -- ← ОДИН раз за цикл
                                locust_larva_phase = "wait_select"
                                locust_larva_timer = 0
                                locust_larva_retries = 0
                            else
                                locust_larva_retries = locust_larva_retries + 1
                                if locust_larva_retries > 40 then
                                    locust_larva_phase = nil
                                    locust_larva_timer = 0
                                    locust_larva_retries = 0
                                    player.addMessage("§c[Larva] Slot not found, abort")
                                end
                            end
                        end

                    elseif locust_larva_phase == "wait_select" then
                        -- Ждём 31 тик после смены слота, затем один useItem()
                        if locust_larva_timer >= 31 then
                            if player.input.getSelectedSlot() == locust_larva_slot then
                                player.input.useItem()  -- ← ОДИН раз за цикл, задержка 31 тик
                                locust_larva_phase = "wait_use"
                                locust_larva_timer = 0
                            else
                                -- Слот не встал — попробовать ещё раз
                                locust_larva_retries = locust_larva_retries + 1
                                if locust_larva_retries > 10 then
                                    locust_larva_phase = nil
                                    locust_larva_timer = 0
                                    locust_larva_retries = 0
                                    player.addMessage("§c[Larva] Failed to switch slot, abort")
                                else
                                    locust_larva_phase = "select"
                                    locust_larva_timer = 0
                                end
                            end
                        end
						
						local total = countLocustLarvaInHotbar()
						if total <= 1 then
							locust_larva_phase = nil
                            locust_larva_timer = 0
                            locust_larva_retries = 0
							input.setSelectedSlot(0)
							last_state2 = "Farming"
							player.addMessage("§a[Larva] Done. Left in hotbar: " .. total)
						end
                    elseif locust_larva_phase == "wait_use" then
                        -- Ждём регистрации использования предмета
                        if locust_larva_timer >= 3 then
                            locust_larva_phase = "select"
                            locust_larva_timer = 0
                        end
						
						local total = countLocustLarvaInHotbar()
						if total <= 1 then
							locust_larva_phase = nil
                            locust_larva_timer = 0
                            locust_larva_retries = 0
							input.setSelectedSlot(0)
							last_state2 = "Farming"
							player.addMessage("§a[Larva] Done. Left in hotbar: " .. total)
						end
                    end

                    -- ВАЖНО: обновить last_state2 перед return,
                    -- иначе на следующем тике сработает setSelectedSlot(0) сверху и слот будет прыгать.
                    last_state2 = "Farming"
                    return
                end
				-- Spray
				if spray_cooldown_ticks > 0 then
					spray_cooldown_ticks = spray_cooldown_ticks - 1
				end
                -- === NEW: подготовка Sprayonator (открытие GUI + выбор типа) ===
				if spray_prep_phase then
					spray_prep_timer = spray_prep_timer + 1

					if spray_prep_phase == "opening" then
						if spray_prep_timer == 1 then
							input.setPressedRight(false)
							input.setPressedLeft(false)
							input.setPressedForward(false)
							input.setPressedBack(false)
							input.setPressedUse(false)
							input.setPressedSneak(false)
							input.setSelectedSlot(spray_slot)
							input.setPressedAttack(true)   -- ЛКМ открывает GUI
						elseif spray_prep_timer >= 3 then
							input.setPressedAttack(false)
							spray_prep_phase = "wait_open"
							spray_prep_timer = 0
						end

					elseif spray_prep_phase == "wait_open" then
						-- Ждём пока GUI реально откроется и предметы синхронизируются
						if player.inventory.isContainerScreenOpened() then
							if spray_prep_timer >= 35 then
								local targetSlot = findSpraySlot(spray_target_type)
								if not targetSlot then
									spray_prep_phase = nil
									spray_prep_timer = 0
									spray_target_type = nil
									player.addMessage("§c[Spray] Target slot not found")
								else
									local item = player.inventory.getStackFromContainer(targetSlot)
									if item and isSpraySelected(item) then
										-- Уже выбран правильный слот → не кликаем
										spray_prep_phase = "closing"
										spray_prep_timer = 0
									elseif item then
										player.addMessage("§6[Spray] Clicked: " .. targetSlot)
										player.inventory.leftClick(targetSlot)
										spray_prep_phase = "click"
										spray_prep_timer = 0
									end
								end
							end
						elseif spray_prep_timer > 60 then
							-- GUI так и не открылось за ~2 сек
							spray_prep_phase = nil
							spray_prep_timer = 0
							spray_target_type = nil
							player.addMessage("§c[Spray] GUI did not open, abort")
						end
					elseif spray_prep_phase == "click" then
						if spray_prep_timer >= 35 then
							local targetSlot = findSpraySlot(spray_target_type)
							if targetSlot then
								player.addMessage("§6[Spray] Clicked: " .. targetSlot)
								player.inventory.leftClick(targetSlot)
							end
							spray_prep_phase = "wait_select"
							spray_prep_timer = 0
						end
					elseif spray_prep_phase == "wait_select" then
						-- Ждём пока клик обработается сервером и слот станет зачарованным
						if spray_prep_timer >= 25 then
							local targetSlot = findSpraySlot(spray_target_type)
							local item = targetSlot and player.inventory.getStackFromContainer(targetSlot)
							if item and isSpraySelected(item) then
								spray_prep_phase = "closing"
								spray_prep_timer = 0
							elseif spray_prep_timer > 60 then
								-- ~1.5 сек, слот так и не стал зачарованным
								spray_prep_phase = nil
								spray_prep_timer = 0
								spray_target_type = nil
								player.addMessage("§c[Spray] Selection timeout")
							end
						end

					elseif spray_prep_phase == "closing" then
						if spray_prep_timer == 1 then
							player.inventory.leftClick(49)
						elseif spray_prep_timer >= 42 then
							current_spray_type = spray_target_type
							spray_empty_attempts = 0
							player.inventory.leftClick(49)
							player.addMessage("§a[Spray] Selected: " .. tostring(spray_target_type))
							spray_prep_phase = nil
							spray_prep_timer = 0
							spraying = true
							spray_timer = 0
						end
					end
					return
				end

				-- === Использование спрейонатора (правый клик) ===
				if spraying then
					spray_timer = spray_timer + 1
					if spray_timer == 1 then
						input.setPressedRight(false)
						input.setPressedLeft(false)
						input.setPressedForward(false)
						input.setPressedBack(false)
						input.setPressedAttack(false)
						input.setPressedUse(false)
						input.setPressedSneak(false)
						input.setSelectedSlot(spray_slot)
					elseif spray_timer == 9 then
						if input.getSelectedSlot() == spray_slot then
							input.useItem()
						end
					elseif spray_timer >= 12 then
						input.setSelectedSlot(0)
						spraying = false
						spray_slot = nil
						spray_timer = 0
						spray_cooldown_ticks = 200
						spray_post_use_pending = true
						player.addMessage("§a[Spray] Used Sprayonator!")
					end
					return
				end

				-- === Периодическая проверка ===
				spray_check_tick = spray_check_tick + 1
				if spray_check_tick >= 45 and spray_cooldown_ticks == 0 and config.auto_spray then
					spray_check_tick = 0

					-- Пост-проверка: если опрыскали, но плот всё ещё "None" — спрейонатор пуст
					if spray_post_use_pending then
						spray_post_use_pending = false
						if getSprayFromTab(cachedTab) == "None" and current_spray_type then
							spray_empty_attempts = spray_empty_attempts + 1
							if spray_empty_attempts >= 2 then
								current_spray_type = nil
								spray_empty_attempts = 0
								player.addMessage("§c[Spray] Sprayonator may be empty — will re-select")
							end
						else
							spray_empty_attempts = 0
						end
					end

					local slot = findSprayonator()
					if slot then
						local plotSpray = getSprayFromTab(cachedTab)

						if plotSpray == "None" then
							-- Плот не опрыскан → можно опрыскивать
							local targetType = determineTargetSpray()
							if targetType and targetType ~= "" then
								if current_spray_type == targetType then
									-- Спрей уже заряжен → не открываем GUI
									spraying = true
									spray_slot = slot
									spray_timer = 0
									spray_check_tick = -20
								else
									-- Нужно зарядить другой спрей
									spray_slot = slot
									spray_target_type = targetType
									spray_prep_phase = "opening"
									spray_prep_timer = 0
									spray_check_tick = -20
								end
							end

						end
					end
				end

                tickForward = 0
                if cachedAlivePests >= config.pest_killing.pest_to_start_kill then
                    savedState = state
                    input.setPressedRight(false)
                    input.setPressedLeft(false)
                    input.setPressedForward(false)
                    input.setPressedAttack(false)
                    input.setPressedUse(false)
                    if config.pest_killing.killing_pests_after_rewarp then
                        if config.auto_compact.on_inventory_full and invUtils.getFreeSlots() <= 2 and not isCrafting then
                            run()
                        end
                        timer = 0
                        state2 = "WarpingDelayPest"
                        teleported = true
                    else
                        if config.auto_compact.on_inventory_full and invUtils.getFreeSlots() <= 2 and not isCrafting then
                            run()
                        end
                        timer = 0
                        state2 = "WarpingDelay"
                        teleported = true
                    end
                elseif isAtAnyPoint(pos, config.warps) and not teleported then
                    input.setPressedRight(false)
                    input.setPressedLeft(false)
                    input.setPressedForward(false)
                    input.setPressedAttack(false)
                    input.setPressedUse(false)
                    if config.pest_hunting_mode then
                        if config.auto_compact.on_inventory_full and invUtils.getFreeSlots() <= 2 and not isCrafting then
                            run()
                        end
                        timer = 0
                        state2 = "ReturnToStart"
                        teleported = true
                    else
                        if config.auto_compact.on_inventory_full and invUtils.getFreeSlots() <= 2 and not isCrafting then
                            run()
                        end
                        if config.pest_killing.killing_pests_after_rewarp then
                            timer = 0
                            state2 = "WarpingDelayPest"
                            teleported = true
                        else
                            timer = 0
                            state2 = "WarpingDelay"
                            teleported = true
                        end
                    end
                else
                    teleported = false
                    grounded = true
                    stopped = false
					
                    cooldown_check_tick = cooldown_check_tick + 1
                    if cooldown_check_tick >= 5 and config.auto_loadout_swap.enabled and config.auto_loadout_swap.spawning_enabled ~= false and config.auto_loadout_swap.spawning_loadout and config.auto_loadout_swap.spawning_loadout > 0 and cachedAlivePests < config.pest_killing.pest_to_start_kill then
                        cooldown_check_tick = 0
                        local cooldown = getCooldownFromTab(cachedTab)
                        if cooldown == "READY" then
                            triggered_2m_this_cycle = false
                            last_cooldown_sec = nil
                            if config.auto_loadout_swap.swap_ready ~= false then
                                if spawning_loadout_equipped then
                                    pest_count_before_spawn = cachedAlivePests
                                    spawning_cooldown_last = -1
                                else
                                    triggered_2m_this_cycle = true
                                    pest_count_before_spawn = cachedAlivePests
                                    pest_spawn_timer = 0
                                    input.setPressedRight(false)
                                    input.setPressedLeft(false)
                                    input.setPressedForward(false)
                                    input.setPressedBack(false)
                                    input.setPressedAttack(false)
                                    input.setPressedUse(false)
                                    input.setPressedSneak(false)
                                    state2 = "PestSpawn"
                                end
                            elseif spawning_loadout_equipped then
                                -- НЕ свапаем на READY. Ждём, пока кулдаун сбросится (спавн подтвердится).
                                spawning_cooldown_last = -1
                            end
                        elseif cooldown then
                            local totalSec = parseCooldownToSeconds(cooldown)
                            local triggered = false

                            if totalSec then
                                if totalSec <= 170 and not triggered_2m_this_cycle and config.auto_loadout_swap.swap_2m and last_cooldown_sec and last_cooldown_sec > 170 then
                                    triggered = true
                                    triggered_2m_this_cycle = true
                                else
                                    if totalSec > 125 then
                                        last_cooldown_sec = totalSec
                                    end
                                    if totalSec <= 10 and config.auto_loadout_swap.swap_10s ~= false then
                                        triggered = true
                                    end
                                end
                            end

                            if triggered then
                                if not spawning_loadout_equipped then
                                    triggered_2m_this_cycle = true
                                    pest_count_before_spawn = cachedAlivePests
                                    pest_spawn_timer = 0
                                    input.setPressedRight(false)
                                    input.setPressedLeft(false)
                                    input.setPressedForward(false)
                                    input.setPressedBack(false)
                                    input.setPressedAttack(false)
                                    input.setPressedUse(false)
                                    input.setPressedSneak(false)
                                    state2 = "PestSpawn"
                                else
                                    pest_count_before_spawn = cachedAlivePests
                                end
                            elseif spawning_loadout_equipped then
                                -- NEW: подтверждение спавна = кулдаун был READY и стал числом,
                                -- либо кулдаун резко вырос (сброс после спавна).
                                local spawn_confirmed = false
                                if totalSec then
                                    if spawning_cooldown_last == -1 then
                                        spawn_confirmed = true
                                    elseif spawning_cooldown_last and totalSec > spawning_cooldown_last + 30 then
                                        spawn_confirmed = true
                                    end
                                    spawning_cooldown_last = totalSec
                                end

                                -- Свапаем только если спавн подтверждён, либо прошло >200s (safety timeout)
                                if spawn_confirmed or (os.time() - spawning_equip_time) > 200 then
                                    pest_fly.setState("Pet eq")
                                    spawning_loadout_equipped = false
                                    spawning_cooldown_last = nil
                                    loadout_switcher.equipLoadout(config.auto_loadout_swap.farming_loadout, function()
                                        pest_fly.setState("Stop")
                                    end, 7, 18)
                                end
                            end
                        else
                            -- cooldown == nil (не распарсился) — только safety timeout
                            if spawning_loadout_equipped and (os.time() - spawning_equip_time) > 200 then
                                pest_fly.setState("Pet eq")
                                spawning_loadout_equipped = false
                                spawning_cooldown_last = nil
                                loadout_switcher.equipLoadout(config.auto_loadout_swap.farming_loadout, function()
                                    pest_fly.setState("Stop")
                                end, 7, 18)
                            end
                        end
                    end

                    if isAllowSwitchDirection() then
                        requestDirectionSwitch()
                    end

                    if not input.isPressedSprinting() then
                        input.setPressedSprinting(true)
                    end
                    if config.mode == "A-W-D" or config.mode == "D-W-A" then
                        input.setPressedForward(true)
                    end

                    simulateBlockBreak()

                    if state == "left" then
                        input.setPressedLeft(false)
                        input.setPressedBack(false)
                        input.setPressedRight(false)
                        if config.mode == "A-W-D" or config.mode == "D-W-A" then
                            input.setPressedLeft(true)
                        elseif config.mode == "A-S" or config.mode == "D-S" then
                            input.setPressedLeft(true)
                        end
                    elseif state == "right" then
                        input.setPressedLeft(false)
                        input.setPressedBack(false)
                        input.setPressedRight(false)
                        if config.mode == "A-W-D" or config.mode == "D-W-A" then
                            input.setPressedRight(true)
                        elseif config.mode == "A-S" or config.mode == "D-S" then
                            input.setPressedBack(true)
                        end
                    end

                    if config.auto_compact.on_inventory_full and invUtils.getFreeSlots() <= 2 and not isCrafting then
                        run()
                    end

                    last_pos = pos
                end
                if isAtAnyPoint(pos, config.starts) then
                    if not player.isOnGround() then
                        input.setPressedSneak(true)
                    else
                        input.setPressedSneak(false)
                    end
                    start_detected = true
                else
                    start_detected = false
                end
                if grounded and not rotated then
                    --rotations.rotateToYawPitch(config.rotations.yaw, config.rotations.pitch)
                    rotated = true
                end
            end
        end
    else
        if stopped == false then
            input.setPressedRight(false)
            input.setPressedLeft(false)
            input.setPressedForward(false)
            input.setPressedAttack(false)
            input.setPressedUse(false)
            stopped = true
        end
    end

    if scriptEnabled then
        philip_call_cooldown = math.max(0, philip_call_cooldown - 1)
    end

    -- Delayed slot restore: the GUI may still be open for a few ticks after the call
    if philip_restore_slot > 0 then
        philip_restore_slot = philip_restore_slot - 1
        if not player.inventory.isAnyScreenOpened() then
            input.setSelectedSlot(0)
            philip_restore_slot = 0
        end
        if philip_restore_slot == 0 then
            if state2 == "PhilipCall" then state2 = "Farming" end
            last_state2 = "Farming"
        end
    end

    if scriptEnabled and philip_call_cooldown == 0 and config.auto_philip ~= false
        and not philip_manual_calling
        and (config.philip_call_method ~= "abiphone" or state2 == "Farming")
        and isAllowPhilipCall(player.inventory.getStack(1)) >= 40 then
        bonus_check_tick = bonus_check_tick + 1
        if bonus_check_tick >= 60 then
            bonus_check_tick = 0
            if cachedTab.body then
                for _, line in ipairs(cachedTab.body) do
                    local rmline = removeMinecraftColors(line)
                    if rmline and rmline:find("Bonus: INACTIVE") then
                        if startPhilipCall() then
                            philip_called = true
                            philip_wait_ticks = 0
                            philip_call_cooldown = 100
                        end
                        break
                    end
                end
            end
        end
    end

    if philip_called then
        philip_wait_ticks = philip_wait_ticks + 1
        if philip_wait_ticks > 200 then
            philip_called = false
        elseif player.inventory.isContainerScreenOpened() then
            local title = player.inventory.getChestTitle()
            if title then
                local rmTitle = removeMinecraftColors(title)
                if rmTitle and (rmTitle:find("Pesthunter") or rmTitle:find("Philip")) then
                    local containerSlots = player.inventory.getContainerSlots() - 36
                    for slot = 0, containerSlots - 1 do
                        local item = player.inventory.getStackFromContainer(slot)
                        if item and item.display_name and item.display_name:find("Empty Vacuum Bag") then
                            player.inventory.leftClick(slot)
                            philip_called = false
                            player.addMessage("§a[Bonus] Collected Empty Vacuum Bag!")
                            break
                        end
                    end
                end
            end
        end
    end

    gcTick = gcTick + 1
    if gcTick >= 5000 then
        gcTick = 0
        collectgarbage()
    end

	if statsSessionStart then
        statsSaveTick = statsSaveTick + 1
        if statsSaveTick >= STATS_SAVE_INTERVAL then
            statsSaveTick = 0
            flushStats()
        end
    end

    last_state2 = state2
end)

local guiOpened = false

registerMessageEvent(function(text, overlay, json)
    if text and not overlay then
		local no_color = removeMinecraftColors(text)
		if no_color:find("You don't have enough") then
			current_spray_type = nil
			spray_empty_attempts = 0
			spray_prep_phase = nil
			spray_prep_timer = 0
			spraying = true
			spray_timer = 0
			spray_cooldown_ticks = 0
		end
		if no_color:find("You sprayed Plot") then
			statistics.used_sprays = statistics.used_sprays + 1
			saveStatistics()
		end
    end
end)

local function openFarmingMenu()
	guiOpened = not guiOpened
    if guiOpened then
        player.addMessage("Farming GUI opened")
    else
        player.addMessage("Farming GUI closed")
    end
end

registerCommand("farming", function(commandname, args)
    openFarmingMenu()
end, function(info)

end)

registerCommand("fmenu", function(commandname, args)
    openFarmingMenu()
end, function(info)

end)

registerImGuiRenderEvent(function()
    if not guiOpened then return end
    imgui.begin("Farming GUI")

    local ok, err = pcall(function()
        local changed = false

        if imgui.beginTabBar("##farmingTabBar", 0) then
            if imgui.beginTabItem("Main") then
                if imgui.button("Set spawn", 70, 20) then
                    table.insert(config.starts, { x = math.floor(player.entity.x), y = math.floor(player.entity.y - 0.8), z = math.floor(player.entity.z) })
                    player.sendCommand("/setspawn")
                    saveConfig()
                end
                imgui.sameLine()
                if imgui.button("Set end", 64, 20) then
                    table.insert(config.warps, { x = math.floor(player.entity.x), y = math.floor(player.entity.y - 0.8), z = math.floor(player.entity.z) })
                    saveConfig()
                end
                for i = #config.starts, 1, -1 do
                    imgui.text("Start " .. i .. ": " .. config.starts[i].x .. ", " .. config.starts[i].z)
                    imgui.sameLine()
                    if imgui.button("X##start" .. i, 20, 0) then
                        table.remove(config.starts, i); changed = true
                    end
                end
                for i = #config.warps, 1, -1 do
                    imgui.text("End " .. i .. ": " .. config.warps[i].x .. ", " .. config.warps[i].z)
                    imgui.sameLine()
                    if imgui.button("X##warp" .. i, 20, 0) then
                        table.remove(config.warps, i); changed = true
                    end
                end

                if imgui.beginCombo("Mode", config.mode) then
                    if imgui.selectable("A-W-D", config.mode == "A-W-D") then
                        config.mode = "A-W-D"; changed = true
                    end
                    imgui.endCombo()
                end

                local ch, v = imgui.checkbox("Pause on server lag", config.pause_on_server_lag)
                if ch then
                    config.pause_on_server_lag = v; changed = true
                end

                ch, v = imgui.checkbox("Auto compact on inv full", config.auto_compact.on_inventory_full)
                if ch then
                    config.auto_compact.on_inventory_full = v; changed = true
                end

                if config.pest_hunting_mode then
                    if imgui.beginCombo("Return dir", dirDisplayName(config.return_direction or "back")) then
                        local dirs = {"back","left","right","forward","back+left","back+right","forward+left","forward+right"}
                        for _, d in ipairs(dirs) do
                            if imgui.selectable(dirDisplayName(d), (config.return_direction or "back") == d) then
                                config.return_direction = d; changed = true
                            end
                        end
                        imgui.endCombo()
                    end
                end

				-- Spray
                ch, v = imgui.checkbox("Auto spray", config.auto_spray)
                if ch then
                    config.auto_spray = v; changed = true
                end
				if config.auto_spray then
					imgui.sameLine()
					imgui.text("type:")
					imgui.sameLine()
					if imgui.beginCombo("##Type", config.spray_type) then
						local dirs = {"Auto"}
						for _, d in ipairs(pests_data.SPRAY) do
							table.insert(dirs, d)
						end
						
						for _, d in ipairs(dirs) do
							if imgui.selectable(d, (config.spray_type or "Auto") == d) then
								config.spray_type = d; changed = true
							end
						end
						imgui.endCombo()
					end
				end
				-- Auto Philip
                ch, v = imgui.checkbox("Auto Philip (bonus)", config.auto_philip or false)
                if ch then
                    config.auto_philip = v; changed = true
                end

                if config.auto_philip then
                    imgui.text("  Call method")
                    imgui.sameLine()
                    if imgui.beginCombo("##PhilipMethod", philipMethodDisplayName(config.philip_call_method or "command")) then
                        if imgui.selectable("/call command", (config.philip_call_method or "command") == "command") then
                            config.philip_call_method = "command"; changed = true
                        end
                        if imgui.selectable("Abiphone (manual)", config.philip_call_method == "abiphone") then
                            config.philip_call_method = "abiphone"; changed = true
                        end
                        imgui.endCombo()
                    end
                end

                imgui.endTabItem()
            end

            if imgui.beginTabItem("Failsafe") then
                local ch, v
                ch, v = imgui.checkbox("Rotation", config.failsafes.rotation)
                if ch then
                    config.failsafes.rotation = v; changed = true
                end

                ch, v = imgui.checkbox("Regrow", config.failsafes.regrow)
                if ch then
                    config.failsafes.regrow = v; changed = true
                end

                ch, v = imgui.checkbox("Teleport", config.failsafes.teleport)
                if ch then
                    config.failsafes.teleport = v; changed = true
                end

                imgui.endTabItem()
            end

            if imgui.beginTabItem("Selling") then
                local ch, v
                ch, v = imgui.checkbox("Bazar", config.auto_sell.bazar or false)
                if ch then
                    config.auto_sell.bazar = v; changed = true
                end

                imgui.separator()
                imgui.text("NPC Items")

                ch, v = imgui.checkbox("Vinyl", config.auto_sell.npc.vinyl or false)
                if ch then
                    config.auto_sell.npc.vinyl = v; changed = true
                end
				
				ch, v = imgui.checkbox("Tool Exp Capsule", config.auto_sell.npc.tool_exp_capsule or false)
                if ch then
                    config.auto_sell.npc.tool_exp_capsule = v; changed = true
                end
				
				ch, v = imgui.checkbox("Bookworm", config.auto_sell.npc.bookworm or false)
                if ch then
                    config.auto_sell.npc.bookworm = v; changed = true
                end
				
				ch, v = imgui.checkbox("Bready Eyes", config.auto_sell.npc.beady_eyes or false)
                if ch then
                    config.auto_sell.npc.beady_eyes = v; changed = true
                end
				
				ch, v = imgui.checkbox("Mantid Claw", config.auto_sell.npc.mantid_claw or false)
                if ch then
                    config.auto_sell.npc.mantid_claw = v; changed = true
                end
			
                ch, v = imgui.checkbox("Dung", config.auto_sell.npc.dung or false)
                if ch then
                    config.auto_sell.npc.dung = v; changed = true
                end

                ch, v = imgui.checkbox("Compost", config.auto_sell.npc.compost or false)
                if ch then
                    config.auto_sell.npc.compost = v; changed = true
                end

				ch, v = imgui.checkbox("Jelly", config.auto_sell.npc.jelly or false)
                if ch then
                    config.auto_sell.npc.jelly = v; changed = true
                end

                ch, v = imgui.checkbox("Overclocker", config.auto_sell.npc.overclocker or false)
                if ch then
                    config.auto_sell.npc.overclocker = v; changed = true
                end

                ch, v = imgui.checkbox("Honey", config.auto_sell.npc.honey or false)
                if ch then
                    config.auto_sell.npc.honey = v; changed = true
                end

                ch, v = imgui.checkbox("Chips", config.auto_sell.npc.chips or false)
                if ch then
                    config.auto_sell.npc.chips = v; changed = true
                end

                ch, v = imgui.checkbox("Plant matter", config.auto_sell.npc.plant_matter or false)
                if ch then
                    config.auto_sell.npc.plant_matter = v; changed = true
                end

                imgui.text("Resources")
                ch, v = imgui.checkbox("  Melon", config.auto_sell.npc.resources.melon or false)
                if ch then
                    config.auto_sell.npc.resources.melon = v; changed = true
                end

                ch, v = imgui.checkbox("  Pumpkin", config.auto_sell.npc.resources.pumpkin or false)
                if ch then
                    config.auto_sell.npc.resources.pumpkin = v; changed = true
                end

                ch, v = imgui.checkbox("  Cactus", config.auto_sell.npc.resources.cactus or false)
                if ch then
                    config.auto_sell.npc.resources.cactus = v; changed = true
                end

                ch, v = imgui.checkbox("  Potato", config.auto_sell.npc.resources.potato or false)
                if ch then
                    config.auto_sell.npc.resources.potato = v; changed = true
                end

                ch, v = imgui.checkbox("  Sugar cane", config.auto_sell.npc.resources.sugar or false)
                if ch then
                    config.auto_sell.npc.resources.sugar = v; changed = true
                end

                ch, v = imgui.checkbox("  Wheat", config.auto_sell.npc.resources.wheat or false)
                if ch then
                    config.auto_sell.npc.resources.wheat = v; changed = true
                end

                ch, v = imgui.checkbox("  Carrot", config.auto_sell.npc.resources.carrot or false)
                if ch then
                    config.auto_sell.npc.resources.carrot = v; changed = true
                end

                ch, v = imgui.checkbox("  Cocoa", config.auto_sell.npc.resources.cocoa or false)
                if ch then
                    config.auto_sell.npc.resources.cocoa = v; changed = true
                end

                ch, v = imgui.checkbox("  Rose", config.auto_sell.npc.resources.rose or false)
                if ch then
                    config.auto_sell.npc.resources.rose = v; changed = true
                end

                ch, v = imgui.checkbox("  Sunflower", config.auto_sell.npc.resources.sunflower or false)
                if ch then
                    config.auto_sell.npc.resources.sunflower = v; changed = true
                end

                ch, v = imgui.checkbox("  Moonflower", config.auto_sell.npc.resources.moonflower or false)
                if ch then
                    config.auto_sell.npc.resources.moonflower = v; changed = true
                end

                ch, v = imgui.checkbox("  Mushroom", config.auto_sell.npc.resources.mushroom or false)
                if ch then
                    config.auto_sell.npc.resources.mushroom = v; changed = true
                end

                imgui.text("Rare Crops")
                ch, v = imgui.checkbox("  Cropie", config.auto_sell.npc.rare_crops.cropie or false)
                if ch then
                    config.auto_sell.npc.rare_crops.cropie = v; changed = true
                end

                ch, v = imgui.checkbox("  Squash", config.auto_sell.npc.rare_crops.squash or false)
                if ch then
                    config.auto_sell.npc.rare_crops.squash = v; changed = true
                end

                ch, v = imgui.checkbox("  Fermento", config.auto_sell.npc.rare_crops.fermento or false)
                if ch then
                    config.auto_sell.npc.rare_crops.fermento = v; changed = true
                end

                ch, v = imgui.checkbox("  Helianthus", config.auto_sell.npc.rare_crops.helianthus or false)
                if ch then
                    config.auto_sell.npc.rare_crops.helianthus = v; changed = true
                end

                imgui.endTabItem()
            end

            if imgui.beginTabItem("Pests") then
                local ch, v
                local si, sv

                ch, v = imgui.checkbox("Pest farmning mode (sethome + return_dir)", config.pest_hunting_mode or false)
                if ch then
                    config.pest_hunting_mode = v; changed = true
                end

				ch, v = imgui.checkbox("Auto Locust Larva (After Home)", config.auto_locust_larva or false)
                if ch then
                    config.auto_locust_larva = v; changed = true
                    if v and countLocustLarvaInHotbar() < 1 then
                        player.addMessage("§c[Farm Macro] No Locust Larva in hotbar!")
                    end
                end

                si, sv = imgui.sliderInt("Pests to start kill", config.pest_killing.pest_to_start_kill or 4, 1, 20)
                if si then
                    config.pest_killing.pest_to_start_kill = sv; changed = true
                end

                if not config.pest_hunting_mode then
                    ch, v = imgui.checkbox("Kill pests after rewarp", config.pest_killing.killing_pests_after_rewarp or false)
                    if ch then
                        config.pest_killing.killing_pests_after_rewarp = v; changed = true
                    end
                end

                imgui.separator()
                imgui.text("Flying height")

                local sf, svf
                sf, svf = imgui.sliderFloat("Min height", config.flying.min_height, 60, 100)
                if sf then
                    config.flying.min_height = svf; changed = true
                end

                sf, svf = imgui.sliderFloat("Max height", config.flying.max_height, 60, 100)
                if sf then
                    config.flying.max_height = svf; changed = true
                end
				
				ch, v = imgui.checkbox("Tracker (vacuum in flight)", config.tracker or false)
                if ch then
                    config.tracker = v; changed = true
                    pest_fly.setTrackerEnabled(v)
                end

                imgui.endTabItem()
            end

            if imgui.beginTabItem("Loaduots") then
                local ch, v = imgui.checkbox("Auto loadout swap", config.auto_loadout_swap.enabled or false)
                if ch then
                    config.auto_loadout_swap.enabled = v; changed = true
                end

                if config.auto_loadout_swap.enabled then
                    local ch, v

                    imgui.text("Farming")
                    imgui.sameLine()
                    ch, v = imgui.checkbox("##Farming", config.auto_loadout_swap.farming_enabled ~= false)
                    if ch then
                        config.auto_loadout_swap.farming_enabled = v; changed = true
                    end
                    imgui.sameLine(0, 5)
                    if imgui.button("-##farm", 20, 0) then
                        config.auto_loadout_swap.farming_loadout = math.max(1,
                            (config.auto_loadout_swap.farming_loadout or 1) - 1)
                        changed = true
                    end
                    imgui.sameLine(0, 0)
                    imgui.text(" " .. (config.auto_loadout_swap.farming_loadout or 1) .. "  ")
                    imgui.sameLine(0, 0)
                    if imgui.button("+##farm", 20, 0) then
                        config.auto_loadout_swap.farming_loadout = math.min(27,
                            (config.auto_loadout_swap.farming_loadout or 1) + 1)
                        changed = true
                    end

                    imgui.text("Killing")
                    imgui.sameLine()
                    ch, v = imgui.checkbox("##Killing", config.auto_loadout_swap.killing_enabled ~= false)
                    if ch then
                        config.auto_loadout_swap.killing_enabled = v; changed = true
                    end
                    imgui.sameLine(0, 5)
                    if imgui.button("-##kill", 20, 0) then
                        config.auto_loadout_swap.killing_loadout = math.max(1,
                            (config.auto_loadout_swap.killing_loadout or 1) - 1)
                        changed = true
                    end
                    imgui.sameLine(0, 0)
                    imgui.text(" " .. (config.auto_loadout_swap.killing_loadout or 1) .. "  ")
                    imgui.sameLine(0, 0)
                    if imgui.button("+##kill", 20, 0) then
                        config.auto_loadout_swap.killing_loadout = math.min(27,
                            (config.auto_loadout_swap.killing_loadout or 1) + 1)
                        changed = true
                    end

                    imgui.text("Spawning")
                    imgui.sameLine()
                    ch, v = imgui.checkbox("Ready", config.auto_loadout_swap.swap_ready ~= false)
                    if ch then
                        config.auto_loadout_swap.swap_ready = v; changed = true
                    end
                    imgui.sameLine()
                    ch, v = imgui.checkbox("10s", config.auto_loadout_swap.swap_10s ~= false)
                    if ch then
                        config.auto_loadout_swap.swap_10s = v; changed = true
                    end
                    imgui.sameLine()
                    ch, v = imgui.checkbox("2m 50s", config.auto_loadout_swap.swap_2m or false)
                    if ch then
                        config.auto_loadout_swap.swap_2m = v; changed = true
                    end

                    local anyTrigger = config.auto_loadout_swap.swap_ready ~= false or
                        config.auto_loadout_swap.swap_10s ~= false or config.auto_loadout_swap.swap_2m
                    if config.auto_loadout_swap.spawning_enabled ~= anyTrigger then
                        config.auto_loadout_swap.spawning_enabled = anyTrigger
                        changed = true
                    end

                    imgui.sameLine(0, 5)
                    if imgui.button("-##spawn", 20, 0) then
                        config.auto_loadout_swap.spawning_loadout = math.max(1,
                            (config.auto_loadout_swap.spawning_loadout or 1) - 1)
                        changed = true
                    end
                    imgui.sameLine(0, 0)
                    imgui.text(" " .. (config.auto_loadout_swap.spawning_loadout or 1) .. "  ")
                    imgui.sameLine(0, 0)
                    if imgui.button("+##spawn", 20, 0) then
                        config.auto_loadout_swap.spawning_loadout = math.min(27,
                            (config.auto_loadout_swap.spawning_loadout or 1) + 1)
                        changed = true
                    end
                end

                imgui.endTabItem()
            end
			
			if imgui.beginTabItem("Humanizer") then
                local ch, v
                ch, v = imgui.checkbox("Enable humanizer", config.humanizer.enabled or false)
                if ch then
                    config.humanizer.enabled = v; changed = true
                end

                if config.humanizer.enabled then
                    imgui.separator()
                    imgui.text("Delay Left -> Right (ms)")
                    local si, sv
                    si, sv = imgui.sliderInt("Min##l2r", config.humanizer.left_to_right_min or 100, 0, 3000)
                    if si then config.humanizer.left_to_right_min = sv; changed = true end
                    si, sv = imgui.sliderInt("Max##l2r", config.humanizer.left_to_right_max or 300, 0, 3000)
                    if si then config.humanizer.left_to_right_max = sv; changed = true end

                    imgui.separator()
                    imgui.text("Delay Right -> Left (ms)")
                    si, sv = imgui.sliderInt("Min##r2l", config.humanizer.right_to_left_min or 100, 0, 3000)
                    if si then config.humanizer.right_to_left_min = sv; changed = true end
                    si, sv = imgui.sliderInt("Max##r2l", config.humanizer.right_to_left_max or 300, 0, 3000)
                    if si then config.humanizer.right_to_left_max = sv; changed = true end
                end

                imgui.endTabItem()
            end
			
			if imgui.beginTabItem("Statistics") then
                imgui.textColored(1.0, 0.65, 0.0, 1.0, "Statistics (total):")
				imgui.textColored(0.7, 0.7, 0.7, 1.0, "  Sprays used: ")
				imgui.sameLine(0, 0)
				imgui.text(tostring(statistics.used_sprays or 0))

				imgui.textColored(0.7, 0.7, 0.7, 1.0, "  Philip called: ")
				imgui.sameLine(0, 0)
				imgui.text(tostring(statistics.called_philip or 0))

				imgui.textColored(0.7, 0.7, 0.7, 1.0, "  Pests killed: ")
				imgui.sameLine(0, 0)
				imgui.text(tostring(statistics.killed_pests or 0))

				local ut = statistics.usage_time or 0
				local ud = math.floor(ut / 86400)
				local uh = math.floor((ut % 86400) / 3600)
				local um = math.floor((ut % 3600) / 60)
				local us = ut % 60
				local timeStr
				if ud > 0 then
					timeStr = string.format("%dd %02d:%02d:%02d", ud, uh, um, us)
				else
					timeStr = string.format("%02d:%02d:%02d", uh, um, us)
				end
				imgui.textColored(0.7, 0.7, 0.7, 1.0, "  Usage time: ")
				imgui.sameLine(0, 0)
				imgui.text(timeStr)

                imgui.endTabItem()
            end

            imgui.endTabBar()
        end

        if changed then
            saveConfig()
        end
    end)

    imgui.endBegin()

    if not ok then
        print("[Farming GUI Error] " .. tostring(err))
    end
end)

registerSendCommandEvent(function(command)
    if command:find("^tptoplot") then
        raftTeleportInProgress = true
		spray_check_tick = 0
    end
	if command:find("^home") or command:find("^warp garden") then
        raftTeleportInProgress = true
		spray_check_tick = 0
    end
    if (command == "setspawn" or command == "setspawnlocation") and location and location == "GARDEN" then
        table.insert(config.starts, { x = math.floor(player.entity.x), y = math.floor(player.entity.y - 0.8), z = math.floor(player.entity.z) })
        config.ground_height = player.entity.y
        config.rotations.yaw = player.entity.yaw
        config.rotations.pitch = player.entity.pitch
        saveConfig()
    end
end)
