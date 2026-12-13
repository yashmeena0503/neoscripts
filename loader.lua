local imgui = require("imgui")
local files = require("files")

local SKIP = { loader = true, autoload = true, init = true }
local SCRIPTS = {}

for _, file in ipairs(files.getFiles("config/neoscripts/scripts")) do
    local name = file:match("^(.*)%.lua$")
    if name and not SKIP[name] then SCRIPTS[#SCRIPTS + 1] = name end
end
local HOOKS = {
    "registerClientTick", "registerClientTickPre", "registerKeyEvent",
    "register2DRenderer", "registerWorldRenderer", "registerImGuiRenderEvent",
}
local state, owner = {}, nil

-- no unregister, so wrap each hook: a script's callbacks get an on/off gate
for _, hook in ipairs(HOOKS) do
    local register = _G[hook]
    _G[hook] = function(fn)
        local s = owner
        register(function(...)
            if not s or s.on then return fn(...) end
        end)
    end
end

-- libs are shared and cached: their hooks must not belong to whoever required them first
local rawRequire = require
require = function(name)
    local prev = owner
    owner = nil
    local module = rawRequire(name)
    owner = prev
    return module
end

local function toggle(name)
    local s = state[name]
    if s then
        s.on = not s.on -- re-enable without re-running, so no duplicate hooks
        return
    end
    s = { on = true }
    owner = s
    local ok, err = pcall(rawRequire, name)
    owner = nil
    if ok then
        state[name] = s
    else
        s.on = false
        print(err)
    end
end

-- NoTitleBar(1) NoResize(2) NoScrollbar(8) NoCollapse(32) AlwaysAutoResize(64) NoBackground(128)
-- NoMove is left out so you can drag it into the corner
local FLAGS = 1 << 16 | 1 | 2 | 8 | 32 | 64 | 128

registerImGuiRenderEvent(function()
    if imgui.begin("Scripts", FLAGS) then
        local ok, err = pcall(function()
            for _, name in ipairs(SCRIPTS) do
                local on = state[name] and state[name].on
                -- 0 = text colour; pure 0/255 works for int or float bindings
                imgui.pushStyleColor(0, on and 0 or 255, on and 255 or 0, 0, 255)
                -- selectable = bare clickable text, highlighted only on hover
                if imgui.selectable(name, false) then toggle(name) end
                imgui.popStyleColor()
            end
        end)
        if not ok then print(err) end
    end
    imgui.endBegin()
end)
