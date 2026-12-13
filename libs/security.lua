local player = require("player")
local world = require("world")

local Security = {}

local handlers = {}

--- Registers a callback fired when the server forces a rotation on the player.
--- @param fn function Called with (yaw, pitch) of the forced rotation.
function Security.onRotated(fn)
    table.insert(handlers, fn)
end

registerServerSideRotationEvent(function(yaw, pitch)
    if yaw < -180 or yaw > 180 then return end
    if pitch < -90 or pitch > 90 then return end

    local rot = player.getRotation()
    if rot.yaw == yaw and rot.pitch == pitch then return end

    player.addMessage("§7[§6Hypixel Cry§7] §cYou got rotated!")
    local pos = player.getPos()
    world.playSound(pos.x, pos.y, pos.z, "minecraft:block.anvil.place", 100, 1)
    for _, fn in ipairs(handlers) do fn(yaw, pitch) end
end)

return Security
