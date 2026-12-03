-- ZedWatch's log: every line goes to the console (console.txt), and, while the decision log is on (Options'
-- decisionLog), to Zomboid/Lua/ZedWatch/decisions.log too, with the game's clock in front, so a session can be read back
-- afterwards: what it saw, what each zombie was doing, what it weighed and why it chose, what it equipped.
-- Lines are kept and written once a second (Log.flush), the file opened for appending and closed again each time.

local Log = {}

Log.PATH = "ZedWatch/decisions.log"
Log.enabled = false
-- (At most this many lines a session go to the file; the console has them all.)
Log.MAX_LINES = 50000
local pending, written = {}, 0

function Log.line(text)
    print("[ZedWatch] " .. text)
    if Log.enabled and written + #pending < Log.MAX_LINES then
        local stamp = getTimestampMs and getTimestampMs() or 0
        pending[#pending + 1] = string.format("%d.%03d %s", math.floor(stamp / 1000), stamp % 1000, text)
    end
end

-- The parts of a line, as print would join them.
function Log.join(...)
    local parts = {}
    for i = 1, select("#", ...) do parts[#parts + 1] = tostring(select(i, ...)) end
    return table.concat(parts, " ")
end

function Log.flush()
    if #pending == 0 then return end
    local lines = pending
    pending = {}
    if not getFileWriter then return end
    local ok, writer = pcall(getFileWriter, Log.PATH, true, true)
    if not ok or not writer then return end
    for _, l in ipairs(lines) do writer:writeln(l) end
    written = written + #lines
    if written + 1 >= Log.MAX_LINES then writer:writeln("(the decision log is full for this session)") end
    pcall(function() writer:close() end)
end

return Log
