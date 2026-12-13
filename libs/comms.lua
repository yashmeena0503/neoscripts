local tabbar = require("tabbar")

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

return Comms
