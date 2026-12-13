-- pest_fly.lua
local rotations = require("rotations_v2")
local player = require("player")
local world = require("world")
local scripts = {}
rotations.setRotationSpeed(12)

-- ─── Константы ───────────────────────────────────────────────────────────────

local FLY_CEILING               = 77
local STUCK_THRESHOLD           = 10
local STUCK_MIN_MOVEMENT        = 0.01
local BACK_KEY_DURATION         = 5
local ATTACK_RANGE_SQ           = 6.5 * 6.5 -- 5 * 5
local DOWN_DELAY                = 7
local FORWARD_DURATION          = 50
local TELEPORT_DELAY            = 44
local DISCO_FORWARD_DURATION    = 20

-- ─── Состояние модуля ────────────────────────────────────────────────────────

local currentState              = "Stop"
local lockFailsafe              = false
local pestsKilled               = 0
local prevAliveCount            = 0

local jumpPhase                 = 0
local wasOnGround               = false
local tickCounter               = 0
local stuckTicks                = 0
local backKeyTimer              = 0
local backPressTicks            = 0
local lastPestDistSq            = 999999
local lastPosY                  = nil

local targetPestId              = nil
local backPressedForCurrentPest = false

local teleportCallback          = nil

local slotSelected              = false
local silverfishDeathHeard      = false
local soundKillPending          = false
local lastSoundPos              = nil
local lastPestPos               = nil

-- ─── LookAround (плавный рандомный осмотр после телепорта) ───────────────────

local lookAroundTicks           = 0
local lookAroundDuration        = 0
local lookStartYaw              = 0
local lookStartPitch            = 0
local lookTargetYaw             = 0
local lookTargetPitch           = 0

-- ─── Tracker (использование вакуума в полёте) ────────────────────────────────

local tracker_enabled           = false
local TRACKER_INTERVAL          = 24      -- 1.2s при 20 TPS
local tracker_tick              = 0

local function resetTracker()
    tracker_tick = 0
end

function scripts.setTrackerEnabled(enabled)
    tracker_enabled = enabled and true or false
    if not tracker_enabled then resetTracker() end
end

function scripts.isTrackerEnabled()
    return tracker_enabled
end

local function normalizeYawDelta(d)
    while d > 180 do d = d - 360 end
    while d < -180 do d = d + 360 end
    return d
end

local function startLookAround()
    local rot = player.getRotation()
    lookStartYaw   = (rot and (rot.yaw   or rot)) or 0
    lookStartPitch = (rot and rot.pitch)          or 0

    -- «Прямо» + лёгкий рандом
    lookTargetPitch = -8 + math.random() * 13          -- от -8° до +5°
    lookTargetYaw   = lookStartYaw + (math.random() - 0.5) * 50  -- ±25°

    if math.random() < 0.7 then
        lookAroundDuration = math.random(5, 9)
    else
        lookAroundDuration = math.random(10, 16)
    end
    lookAroundTicks    = 0
end

local function updateLookAround()
    lookAroundTicks = lookAroundTicks + 1
    local t = math.min(1, lookAroundTicks / lookAroundDuration)
    local s = t * t * (3 - 2 * t) -- smoothstep

    local dYaw = normalizeYawDelta(lookTargetYaw - lookStartYaw)
    local yaw   = lookStartYaw + dYaw * s
    local pitch = lookStartPitch + (lookTargetPitch - lookStartPitch) * s

    rotations.rotateToYawPitch(yaw, pitch)

    return lookAroundTicks >= lookAroundDuration
end

-- ─── Текстуры пестов ─────────────────────────────────────────────────────────

local PEST_TEXTURES             = {
    -- BEETLE
    ["ewogICJ0aW1lc3RhbXAiIDogMTcyMzE3OTc4OTkzNCwKICAicHJvZmlsZUlkIiA6ICJlMjc5NjliODYyNWY0NDg1YjkyNmM5NTBhMDljMWMwMSIsCiAgInByb2ZpbGVOYW1lIiA6ICJLRVZJTktFTE9LRSIsCiAgInNpZ25hdHVyZVJlcXVpcmVkIiA6IHRydWUsCiAgInRleHR1cmVzIiA6IHsKICAgICJTS0lOIiA6IHsKICAgICAgInVybCIgOiAiaHR0cDovL3RleHR1cmVzLm1pbmVjcmFmdC5uZXQvdGV4dHVyZS83MGExZTgzNmJmMTk2OGIyZWFhNDgzNzIyN2ExOTIwNGYxNzI5NWQ4NzBlZTllNzU0YmQ2YjZkNjBkZGJlZDNjIgogICAgfQogIH0KfQ=="] = true,
    -- CRICKET
    ["ewogICJ0aW1lc3RhbXAiIDogMTcyMzE3OTgxMTI2NCwKICAicHJvZmlsZUlkIiA6ICJjZjc4YzFkZjE3ZTI0Y2Q5YTIxYmU4NWQ0NDk5ZWE4ZiIsCiAgInByb2ZpbGVOYW1lIiA6ICJNYXR0c0FybW9yU3RhbmRzIiwKICAic2lnbmF0dXJlUmVxdWlyZWQiIDogdHJ1ZSwKICAidGV4dHVyZXMiIDogewogICAgIlNLSU4iIDogewogICAgICAidXJsIiA6ICJodHRwOi8vdGV4dHVyZXMubWluZWNyYWZ0Lm5ldC90ZXh0dXJlL2EyNGM2OWY5NmNlNTU2MjIxZTE5NWM4ZWYyYmZhZDcxZWJmN2Y5NWY1YWU5MTRhNDg0YThkMGVjMjE2NzI2NzQiCiAgICB9CiAgfQp9"] = true,
    -- DRAGONFLY
    ["ewogICJ0aW1lc3RhbXAiIDogMTc2MDQ1MDQxODQzNywKICAicHJvZmlsZUlkIiA6ICIwNjY5Y2E1MGYyZWU0NTQxODhlYWQ3YTM3NTkzNDRlMCIsCiAgInByb2ZpbGVOYW1lIiA6ICJDcjR6eWNsb3duVFYiLAogICJzaWduYXR1cmVSZXF1aXJlZCIgOiB0cnVlLAogICJ0ZXh0dXJlcyIgOiB7CiAgICAiU0tJTiIgOiB7CiAgICAgICJ1cmwiIDogImh0dHA6Ly90ZXh0dXJlcy5taW5lY3JhZnQubmV0L3RleHR1cmUvMjU0YWZmNGMwYjJkY2UzYTY3MjM0OWNjMGVlOWU2ZjNhOWRlZWJlNGIzNTU2ZTg0NjExZWNhMjUwYTc4MjFiZiIsCiAgICAgICJtZXRhZGF0YSIgOiB7CiAgICAgICAgIm1vZGVsIiA6ICJzbGltIgogICAgICB9CiAgICB9CiAgfQp9"] = true,
    -- EARTHWORM
    ["ewogICJ0aW1lc3RhbXAiIDogMTY5NzQ3MDQ1OTc0NywKICAicHJvZmlsZUlkIiA6ICIyNTBlNzc5MjZkNDM0ZDIyYWM2MTQ4N2EyY2M3YzAwNCIsCiAgInByb2ZpbGVOYW1lIiA6ICJMdW5hMTIxMDUiLAogICJzaWduYXR1cmVSZXF1aXJlZCIgOiB0cnVlLAogICJ0ZXh0dXJlcyIgOiB7CiAgICAiU0tJTiIgOiB7CiAgICAgICJ1cmwiIDogImh0dHA6Ly90ZXh0dXJlcy5taW5lY3JhZnQubmV0L3RleHR1cmUvNjQwM2JhNDAyN2EzMzNkOGQyZmQzMmFiNTlkMWNmZGJhYTdkOTA4ZDgwZDIzODFkYjJhNjljYmU2NTQ1MGFkOCIKICAgIH0KICB9Cn0="] = true,
    -- EARTHWORM_PEST_TAIL
    ["ewogICJ0aW1lc3RhbXAiIDogMTY5NzQ3MDQ3ODAzMCwKICAicHJvZmlsZUlkIiA6ICI0NmY3N2NjNmQ2MjU0NjEzYjc2NmYyZDRmMDM2MzZhNiIsCiAgInByb2ZpbGVOYW1lIiA6ICJNaXNzV29sZiIsCiAgInNpZ25hdHVyZVJlcXVpcmVkIiA6IHRydWUsCiAgInRleHR1cmVzIiA6IHsKICAgICJTS0lOIiA6IHsKICAgICAgInVybCIgOiAiaHR0cDovL3RleHR1cmVzLm1pbmVjcmFmdC5uZXQvdGV4dHVyZS9mZDQwYWE1MDkwNTIzNWI2MjhlNzM3OWViMzFmYTQ1Y2Q0MWI1MDNmMDk3MjFkYjNjNDM3ZmNlZTM5MjA3ZGZjIgogICAgfQogIH0KfQ=="] = true,
    -- FIELD_MOUSE
    ["ewogICJ0aW1lc3RhbXAiIDogMTcyNzkwNDc5NzQ1OSwKICAicHJvZmlsZUlkIiA6ICI0MmIwOTMyZDUwMWI0MWQ1YTM4YjEwOTcxYTYwYmYxMyIsCiAgInByb2ZpbGVOYW1lIiA6ICJBaXJib2x0MDc4IiwKICAic2lnbmF0dXJlUmVxdWlyZWQiIDogdHJ1ZSwKICAidGV4dHVyZXMiIDogewogICAgIlNLSU4iIDogewogICAgICAidXJsIiA6ICJodHRwOi8vdGV4dHVyZXMubWluZWNyYWZ0Lm5ldC90ZXh0dXJlL2YzNzllMDkyNTI4MTczMTRiZDBiNjk0ZjdkNTNiNDhhZjJjN2ZhODQ5OTEwOTgwMmE0MWJiMjk0ZDJmOTNlM2UiLAogICAgICAibWV0YWRhdGEiIDogewogICAgICAgICJtb2RlbCIgOiAic2xpbSIKICAgICAgfQogICAgfQogIH0KfQ=="] = true,
    -- FIREFLY
    ["ewogICJ0aW1lc3RhbXAiIDogMTc2MDQ1MDQyMjEzNiwKICAicHJvZmlsZUlkIiA6ICIzNDY4Y2VjMWFlOTY0YWRmYWQyNjEzMGEwZGQ0NjRkYyIsCiAgInByb2ZpbGVOYW1lIiA6ICJzdXJlZWxta18iLAogICJzaWduYXR1cmVSZXF1aXJlZCIgOiB0cnVlLAogICJ0ZXh0dXJlcyIgOiB7CiAgICAiU0tJTiIgOiB7CiAgICAgICJ1cmwiIDogImh0dHA6Ly90ZXh0dXJlcy5taW5lY3JhZnQubmV0L3RleHR1cmUvNGNlNzllOTBhZGYzNDcxOGYzMTNlYzI0ZDZjNjEzNWI2OWIzNzg4YzYxODQ5ODQ0NmNjYzgzY2E2NDBjMGIxNCIsCiAgICAgICJtZXRhZGF0YSIgOiB7CiAgICAgICAgIm1vZGVsIiA6ICJzbGltIgogICAgICB9CiAgICB9CiAgfQp9"] = true,
    -- FIREFLY_FLASH
    ["ewogICJ0aW1lc3RhbXAiIDogMTc2MDQ1MDQyMzg4OSwKICAicHJvZmlsZUlkIiA6ICIyY2Y2MzExZjUyMTM0NTE2YTEyNTY3NWUwMzk3NmU2MSIsCiAgInByb2ZpbGVOYW1lIiA6ICJmaWdodHN0b2NrIiwKICAic2lnbmF0dXJlUmVxdWlyZWQiIDogdHJ1ZSwKICAidGV4dHVyZXMiIDogewogICAgIlNLSU4iIDogewogICAgICAidXJsIiA6ICJodHRwOi8vdGV4dHVyZXMubWluZWNyYWZ0Lm5ldC90ZXh0dXJlLzNlNTI3ODJkN2YyYWFlZThhZjViYTI5MjhmZWM3ODg1ZTk0ODc5MzM0YzIyOTZiYzllN2UyZGJjNTQxOGU1OGYiLAogICAgICAibWV0YWRhdGEiIDogewogICAgICAgICJtb2RlbCIgOiAic2xpbSIKICAgICAgfQogICAgfQogIH0KfQ=="] = true,
    -- FLY
    ["ewogICJ0aW1lc3RhbXAiIDogMTY5Njk0NTA2MzI4MSwKICAicHJvZmlsZUlkIiA6ICJjN2FmMWNkNjNiNTE0Y2YzOGY4NWQ2ZDUxNzhjYThlNCIsCiAgInByb2ZpbGVOYW1lIiA6ICJtb25zdGVyZ2FtZXIzMTUiLAogICJzaWduYXR1cmVSZXF1aXJlZCIgOiB0cnVlLAogICJ0ZXh0dXJlcyIgOiB7CiAgICAiU0tJTiIgOiB7CiAgICAgICJ1cmwiIDogImh0dHA6Ly90ZXh0dXJlcy5taW5lY3JhZnQubmV0L3RleHR1cmUvOWQ5MGU3Nzc4MjZhNTI0NjEzNjhlMjZkMWIyZTE5YmZhMWJhNTgyZDYwMjQ4M2U1NDVmNDEyNGQwZjczMTg0MiIKICAgIH0KICB9Cn0="] = true,
    -- LOCUST
    ["ewogICJ0aW1lc3RhbXAiIDogMTY5NzU1NzA3NzAzNywKICAicHJvZmlsZUlkIiA6ICI0YjJlMGM1ODliZjU0ZTk1OWM1ZmJlMzg5MjQ1MzQzZSIsCiAgInByb2ZpbGVOYW1lIiA6ICJfTmVvdHJvbl8iLAogICJzaWduYXR1cmVSZXF1aXJlZCIgOiB0cnVlLAogICJ0ZXh0dXJlcyIgOiB7CiAgICAiU0tJTiIgOiB7CiAgICAgICJ1cmwiIDogImh0dHA6Ly90ZXh0dXJlcy5taW5lY3JhZnQubmV0L3RleHR1cmUvNGIyNGE0ODJhMzJkYjFlYTc4ZmI5ODA2MGIwYzJmYTRhMzczY2JkMThhNjhlZGRkZWI3NDE5NDU1YTU5Y2RhOSIKICAgIH0KICB9Cn0="] = true,
    -- MITE
    ["ewogICJ0aW1lc3RhbXAiIDogMTY5Njg3MDQxOTcyNSwKICAicHJvZmlsZUlkIiA6ICJkYjYzNWE3MWI4N2U0MzQ5YThhYTgwOTMwOWFhODA3NyIsCiAgInByb2ZpbGVOYW1lIiA6ICJFbmdlbHMxNzQiLAogICJzaWduYXR1cmVSZXF1aXJlZCIgOiB0cnVlLAogICJ0ZXh0dXJlcyIgOiB7CiAgICAiU0tJTiIgOiB7CiAgICAgICJ1cmwiIDogImh0dHA6Ly90ZXh0dXJlcy5taW5lY3JhZnQubmV0L3RleHR1cmUvYmU2YmFmNjQzMWE5ZGFhMmNhNjA0ZDVhM2MyNmU5YTc2MWQ1OTUyZjA4MTcxNzRhNGZlMGI3NjQ2MTZlMjFmZiIKICAgIH0KICB9Cn0="] = true,
    -- MOSQUITO
    ["ewogICJ0aW1lc3RhbXAiIDogMTY5Njk0NTAyOTQ2MSwKICAicHJvZmlsZUlkIiA6ICI3NTE0NDQ4MTkxZTY0NTQ2OGM5NzM5YTZlMzk1N2JlYiIsCiAgInByb2ZpbGVOYW1lIiA6ICJUaGFua3NNb2phbmciLAogICJzaWduYXR1cmVSZXF1aXJlZCIgOiB0cnVlLAogICJ0ZXh0dXJlcyIgOiB7CiAgICAiU0tJTiIgOiB7CiAgICAgICJ1cmwiIDogImh0dHA6Ly90ZXh0dXJlcy5taW5lY3JhZnQubmV0L3RleHR1cmUvNTJhOWZlMDViYzY2M2VmY2QxMmU1NmEzY2NjNWVjMDM1YmY1NzdiNzg3MDg1NDhiNmY0ZmZjZjFkMzBlY2NmZSIKICAgIH0KICB9Cn0="] = true,
    -- MOTH
    ["ewogICJ0aW1lc3RhbXAiIDogMTY5Njg3MDQwNTk1NCwKICAicHJvZmlsZUlkIiA6ICJiMTUyZDlhZTE1MTM0OWNmOWM2NmI0Y2RjMTA5NTZjOCIsCiAgInByb2ZpbGVOYW1lIiA6ICJNaXNxdW90aCIsCiAgInNpZ25hdHVyZVJlcXVpcmVkIiA6IHRydWUsCiAgInRleHR1cmVzIiA6IHsKICAgICJTS0lOIiA6IHsKICAgICAgInVybCIgOiAiaHR0cDovL3RleHR1cmVzLm1pbmVjcmFmdC5uZXQvdGV4dHVyZS82NTQ4NWM0YjM0ZTViNTQ3MGJlOTRkZTEwMGU2MWY3ODE2ZjgxYmM1YTExZGZkZjBlY2NmODkwMTcyZGE1ZDBhIgogICAgfQogIH0KfQ=="] = true,
    -- PRAYING_MANTIS
    ["ewogICJ0aW1lc3RhbXAiIDogMTc2MDQ1MDQxOTYxMiwKICAicHJvZmlsZUlkIiA6ICI0OWIzODUyNDdhMWY0NTM3YjBmN2MwZTFmMTVjMTc2NCIsCiAgInByb2ZpbGVOYW1lIiA6ICJiY2QyMDMzYzYzZWM0YmY4IiwKICAic2lnbmF0dXJlUmVxdWlyZWQiIDogdHJ1ZSwKICAidGV4dHVyZXMiIDogewogICAgIlNLSU4iIDogewogICAgICAidXJsIiA6ICJodHRwOi8vdGV4dHVyZXMubWluZWNyYWZ0Lm5ldC90ZXh0dXJlLzFlMDRiYjYzNjdjYWE0ZTg4ZjVmZDBlZTgwZjA3NDVkMTM3YTYwNjAyMjNkYmJjNDJhMTY0NzFmZGY2NGJiODMiLAogICAgICAibWV0YWRhdGEiIDogewogICAgICAgICJtb2RlbCIgOiAic2xpbSIKICAgICAgfQogICAgfQogIH0KfQ=="] = true,
    -- RAT
    ["ewogICJ0aW1lc3RhbXAiIDogMTYxODQxOTcwMTc1MywKICAicHJvZmlsZUlkIiA6ICI3MzgyZGRmYmU0ODU0NTVjODI1ZjkwMGY4OGZkMzJmOCIsCiAgInByb2ZpbGVOYW1lIiA6ICJCdUlJZXQiLAogICJzaWduYXR1cmVSZXF1aXJlZCIgOiB0cnVlLAogICJ0ZXh0dXJlcyIgOiB7CiAgICAiU0tJTiIgOiB7CiAgICAgICJ1cmwiIDogImh0dHA6Ly90ZXh0dXJlcy5taW5lY3JhZnQubmV0L3RleHR1cmUvYThhYmI0NzFkYjBhYjc4NzAzMDExOTc5ZGM4YjQwNzk4YTk0MWYzYTRkZWMzZWM2MWNiZWVjMmFmOGNmZmU4IiwKICAgICAgIm1ldGFkYXRhIiA6IHsKICAgICAgICAibW9kZWwiIDogInNsaW0iCiAgICAgIH0KICAgIH0KICB9Cn0="] = true,
    -- SLUG
    ["ewogICJ0aW1lc3RhbXAiIDogMTY5NzQ3MDQ0MzA4MiwKICAicHJvZmlsZUlkIiA6ICJkOGNkMTNjZGRmNGU0Y2IzODJmYWZiYWIwOGIyNzQ4OSIsCiAgInByb2ZpbGVOYW1lIiA6ICJaYWNoeVphY2giLAogICJzaWduYXR1cmVSZXF1aXJlZCIgOiB0cnVlLAogICJ0ZXh0dXJlcyIgOiB7CiAgICAiU0tJTiIgOiB7CiAgICAgICJ1cmwiIDogImh0dHA6Ly90ZXh0dXJlcy5taW5lY3JhZnQubmV0L3RleHR1cmUvN2E3OWQwZmQ2NzdiNTQ1MzA5NjExMTdlZjg0YWRjMjA2ZTJjYzUwNDVjMTM0NGQ2MWQ3NzZiZjhhYzJmZTFiYSIKICAgIH0KICB9Cn0="] = true,
}

-- ─── Humanizer: задержка слежения за пестом ─────────────────────────────────

local aimTargetYaw              = 0
local aimTargetPitch            = 0
local aimTickCounter            = 0
local aimRefreshInterval        = 3
local aimPestId                 = nil

local function resetAimTracking()
    aimPestId = nil
    aimTickCounter = 0
end

local function delayedRotateTo(pest, targetYaw, targetPitch, isAttacking)
    -- При смене цели — сразу наводимся (иначе «въедем» в пустоту)
    if aimPestId ~= pest.id then
        aimPestId        = pest.id
        aimTargetYaw     = targetYaw
        aimTargetPitch   = targetPitch
        aimTickCounter   = 0
        aimRefreshInterval = isAttacking and math.random(2, 4) or math.random(3, 5)
        rotations.rotateToYawPitch(aimTargetYaw, aimTargetPitch)
        return
    end

    aimTickCounter = aimTickCounter + 1

    local dYaw   = math.abs(normalizeYawDelta(targetYaw - aimTargetYaw))
    local dPitch = math.abs(targetPitch - aimTargetPitch)

    -- Обновляем цель редко (humanizer), либо мгновенно если пест резко ушёл
    if aimTickCounter >= aimRefreshInterval or dYaw > 25 or dPitch > 15 then
        aimTargetYaw   = targetYaw
        aimTargetPitch = targetPitch
        aimTickCounter = 0
        aimRefreshInterval = isAttacking and math.random(2, 4) or math.random(3, 5)
    end

    rotations.rotateToYawPitch(aimTargetYaw, aimTargetPitch)
end

-- ─── Утилиты ─────────────────────────────────────────────────────────────────

local function stripColorCodes(str)
    if not str then return "" end
    return str:gsub("§[0-9a-fk-or]", "")
end

local function isPest(entity)
    if entity == nil then return false end
    if entity.head == nil then return false end
    if entity.head.head_texture == nil then return false end
    return PEST_TEXTURES[entity.head.head_texture] == true
end

local function horizontalDistSq(x1, z1, x2, z2)
    local dx = x2 - x1
    local dz = z2 - z1
    return dx * dx + dz * dz
end

local function findNearestPest(entities, pos)
    if not entities or not pos then return nil end
    local nearest = nil
    local nearestDistSq = math.huge
    for _, entity in ipairs(entities) do
        if isPest(entity) then
            local distSq = horizontalDistSq(pos.x, pos.z, entity.x, entity.z)
            if distSq < nearestDistSq then
                nearestDistSq = distSq
                nearest = entity
            end
        end
    end
    return nearest
end

local function parseAliveFromTab()
    local tab = player.getTab()
    if not tab then return 0 end
    if not tab.body then return 0 end

    for _, line in ipairs(tab.body) do
        local clean = stripColorCodes(line)
        local value = clean:match("Alive:%s*(%d+)")
        if value then
            return tonumber(value) or 0
        end
    end
    return 0
end

local function parsePlotsFromTab()
    local tab = player.getTab()
    if not tab then return {} end
    if not tab.body then return {} end

    local plots = {}
    for _, line in ipairs(tab.body) do
        local clean = stripColorCodes(line)
        local plotsStr = clean:match("Plots:%s*(.+)")
        if plotsStr then
            for numStr in plotsStr:gmatch("%d+") do
                local num = tonumber(numStr)
                if num then
                    plots[#plots + 1] = num
                end
            end
            break
        end
    end
    return plots
end

-- ─── Публичный API ───────────────────────────────────────────────────────────

function scripts.setFlyHeight(height)
    FLY_CEILING = height
end

function scripts.setState(newState)
    currentState = newState
end

function scripts.getState()
    return currentState
end

function scripts.setLockFailsafe(value)
    lockFailsafe = value
end

function scripts.getLockFailsafe()
    return lockFailsafe
end

function scripts.getPestsKilled()
    return pestsKilled
end

function scripts.getAlivePests()
    local alive = parseAliveFromTab()
    if soundKillPending then
        if alive == 0 then soundKillPending = false end
        prevAliveCount = alive
        return 0
    end
    if alive < prevAliveCount then
        pestsKilled = pestsKilled + (prevAliveCount - alive)
    end
    prevAliveCount = alive
    return alive
end

function scripts.setTeleportCallback(callback)
    teleportCallback = callback
end

function scripts.getPestPlots()
    return #parsePlotsFromTab()
end

local pest_pitch_offset = 5

registerSoundPlay(function(info)
    if info and info.name == "minecraft:entity.silverfish.death" then
        silverfishDeathHeard = true
        lastSoundPos = info.position
    end
end)

registerClientTickPre(function()
	rotations.update()
    local pos = player.getPos()
    if not pos or not player then return end

    local posY = tonumber(pos.y) or 0
    local onGround = player.isOnGround()
    local entities = world.getArmorStandEntities()

    -- Отслеживание застревания
    local dy = 0
    if lastPosY then dy = math.abs(posY - lastPosY) end
    if (currentState == "Up" or currentState == "Forward" or currentState == "Moving") then
        if dy < STUCK_MIN_MOVEMENT then stuckTicks = stuckTicks + 1 else stuckTicks = 0 end
    else
        stuckTicks = 0
    end
    lastPosY = posY

    -- ── State Machine ───────────────────────────────────────────────────

    if currentState == "Stop" or currentState == "Selling" then
		resetAimTracking()
        return
    elseif currentState == "Up" then
        if posY <= FLY_CEILING then
            if onGround and not wasOnGround then jumpPhase = 1 end
            if jumpPhase == 1 then
                player.input.setPressedJump(false); jumpPhase = 2
            elseif jumpPhase == 2 then
                player.input.setPressedJump(true); jumpPhase = 3
            elseif jumpPhase == 3 then
                player.input.setPressedJump(false); jumpPhase = 0
            elseif not onGround and backKeyTimer == 0 then
                player.input.setPressedJump(true)
            elseif onGround and backKeyTimer == 0 then
                if posY < FLY_CEILING - 1 then jumpPhase = 1 else player.input.setPressedJump(false) end
            else
                player.input.setPressedJump(false)
            end
            wasOnGround = onGround
            if stuckTicks >= STUCK_THRESHOLD then
                backKeyTimer = BACK_KEY_DURATION; stuckTicks = 0; jumpPhase = 0
            end
            if backKeyTimer > 0 then
                player.input.setPressedBack(true); player.input.setPressedForward(false); backKeyTimer = backKeyTimer - 1
            else
                player.input.setPressedBack(false)
            end
        else
            jumpPhase = 0; wasOnGround = false; player.input.setPressedJump(false); player.input.setPressedBack(false)
            currentState = "Forward"
			resetTracker()
        end
    elseif currentState == "Down" then
        tickCounter = tickCounter + 1
        if tickCounter > DOWN_DELAY then
            startLookAround()
            --currentState = "LookAround"
			currentState = "Up"
            tickCounter = 0
        end
    elseif currentState == "LookAround" then
        if updateLookAround() then
            currentState = "Up"
            tickCounter = 0
        end
    elseif currentState == "Down2" then
        tickCounter = tickCounter + 1
        if tickCounter > DOWN_DELAY then
            currentState = "Stop"; tickCounter = 0
        end
    elseif currentState == "Teleport" then
        local plots = parsePlotsFromTab()
        if #plots > 0 then
            lockFailsafe = true
            player.sendCommand("/tptoplot " .. plots[1])
            currentState = "Down"
        else
            lockFailsafe = true; currentState = "Down2"; player.sendCommand("/warp garden")
            if teleportCallback then teleportCallback() end
        end
    elseif currentState == "Forward" then
        tickCounter = tickCounter + 1
        local nearbyPest = findNearestPest(entities, pos)
        if nearbyPest then
            local distSq = horizontalDistSq(pos.x, pos.z, nearbyPest.x, nearbyPest.z)
            if distSq < 144 then
                currentState = "Moving"
                tickCounter = 0
                slotSelected = false
                targetPestId = nearbyPest.id
                backPressedForCurrentPest = false
				resetAimTracking()
            end
        end
        if currentState ~= "Moving" then
            player.input.setPressedForward(true)
            if not player.input.isPressedSprinting() then
                player.input.setPressedSprinting(true)
            end
			
			-- Tracker: вакуум из 1 слота, использование раз в 1.2с
            if tracker_enabled then
                if player.input.getSelectedSlot() ~= 1 then
                    player.input.setSelectedSlot(1)
                end
                tracker_tick = tracker_tick + 1
                if tracker_tick >= TRACKER_INTERVAL then
                    tracker_tick = 0
                    player.input.leftClick()          -- ПКМ (вакуум)
                    -- Если нужен именно ЛКМ-удар — замени на:
                    -- player.input.mineBlock()
                end
            else
                tracker_tick = 0
            end
			
            local forwardDuration = FORWARD_DURATION
            if tickCounter > forwardDuration then
                currentState = "Moving"; tickCounter = 0; slotSelected = false
            end
        end
    elseif currentState == "TeleportDelay" then
        tickCounter = tickCounter + 1
        if tickCounter > TELEPORT_DELAY then
            currentState = "Teleport"; tickCounter = 0
        end

        -- ── Moving: ПОИСК БЛИЖАЙШЕГО ВРЕДИТЕЛЯ ─────────────────────────────────
    elseif currentState == "Moving" then
        local pest = nil
        if targetPestId then
            for _, entity in ipairs(entities) do
                if entity.id == targetPestId and isPest(entity) then
                    pest = entity
                    break
                end
            end
        end
        if not pest then
            pest = findNearestPest(entities, pos)
            if pest then
                targetPestId = pest.id
                backPressedForCurrentPest = false
				resetAimTracking()
            end
        end

        if pest then
            lastPestPos = {x = pest.x, y = pest.y, z = pest.z}

            local distSq = horizontalDistSq(pos.x, pos.z, pest.x, pest.z)
            local rotation = world.getRotation(pest.x, pest.y + 2, pest.z)

            -- Динамический радиус
            local current_attack_range = 6.5 * 6.5
            local allow_down = false
            if player.entity.main_hand then
                local sid = player.entity.main_hand.skyblock_id
                if sid == "SKYMART_VACUUM" or sid == "SKYMART_TURBO_VACUUM" then
                    current_attack_range = 3 * 3; allow_down = true
                elseif sid == "SKYMART_HYPER_VACUUM" then
                    current_attack_range = 4 * 4
                elseif sid == "INFINI_VACUUM" then
                    current_attack_range = 5 * 5
                end
            end

            if distSq > current_attack_range then
                delayedRotateTo(pest, rotation.yaw, rotation.pitch + pest_pitch_offset, false)
                player.input.setPressedSprinting(true)
                player.input.setPressedForward(true)
                player.input.setPressedUse(false)
                player.input.setPressedSneak(false)
            else
                if not backPressedForCurrentPest then
                    backPressTicks = 10
                    backPressedForCurrentPest = true
					pest_pitch_offset = math.random(5, 11)
                end

                -- Атака и удержание позиции
                local diff = pos.y - pest.y
                if diff > 5 and allow_down then player.input.setPressedSneak(true) else player.input.setPressedSneak(false) end

                player.input.setPressedUse(true)
                player.input.setPressedSprinting(false)
                player.input.setPressedForward(false)
                if not slotSelected then
                    player.input.setSelectedSlot(1)
                    slotSelected = true
                end
                delayedRotateTo(pest, rotation.yaw, rotation.pitch, true)
            end
        else
            -- Пестов нет (все убиты)
            player.input.setPressedForward(false)
            player.input.setPressedUse(false)
            player.input.setPressedBack(false)
			resetAimTracking()
            currentState = "TeleportDelay"
            tickCounter = 0
            backPressTicks = 0
            targetPestId = nil
            backPressedForCurrentPest = false
            rotations.stop()
            slotSelected = false
        end

        -- Обработка таймера кнопки назад
        if backPressTicks > 0 then
            player.input.setPressedBack(true)
            backPressTicks = backPressTicks - 1
        else
            -- Если таймер кончился, не забываем отпустить (если не в режиме взлета/застревания)
            if currentState == "Moving" then
                player.input.setPressedBack(false)
            end
        end
    end
end)

return scripts
