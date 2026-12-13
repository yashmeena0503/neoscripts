local player = require("player")

local Tabbar = {}

--- Returns the tab list body lines with colour codes stripped.
--- @return table Array of strings; empty if no tab list is available.
function Tabbar.getLines()
    local tab = player.getTab()
    local lines = {}
    if not tab or not tab.body then return lines end
    for _, line in ipairs(tab.body) do
        lines[#lines + 1] = (line:gsub("§[0-9a-fk-or]", ""))
    end
    return lines
end

--- Dumps the tab body as raw text, one numbered line per entry, for pasting into a chat.
--- @return string The dump, or "no tab body" if there are no lines.
function Tabbar.dump()
    local lines = Tabbar.getLines()
    if #lines == 0 then return "no tab body" end
    local out = {}
    for i, line in ipairs(lines) do
        out[i] = string.format("[%d] %q", i, line)
    end
    return table.concat(out, "\n")
end

return Tabbar
