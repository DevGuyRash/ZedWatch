-- ZedWatch's log: every line goes to the console (console.txt), and, while the decision log is on (Options'
-- decisionLog), to Zomboid/Lua/ZedWatch/decisions.log too, with the game's clock in front, so a session can be read back
-- afterwards: what it saw, what each zombie was doing, what it weighed and why it chose, what it equipped.
-- Lines are kept and written once a second (Log.flush), the file opened for appending and closed again each time.

local Log = {}

Log.PATH = "ZedWatch/decisions.log"
-- (A token written afresh and read back, to know the log's lines reach the disk: Log.flush.)
Log.CHECK = "ZedWatch/decisions-check.txt"
Log.enabled = false
-- (At most this many lines a session go to the file; the console has them all.)
Log.MAX_LINES = 50000
local pending, written = {}, 0
-- What the log last said of itself: on or off, and whether the file could be written (said once each).
local said, wrote, failed = nil, false, nil

-- Say in the console whether the decision log is on and where it writes, each time that changes.
function Log.setEnabled(on)
    on = on == true
    Log.enabled = on
    if said == on then return end
    said = on
    if on then
        print("[ZedWatch] decision log on: writing to Zomboid/Lua/" .. Log.PATH)
        local stamp = getTimestampMs and getTimestampMs() or 0
        pending[#pending + 1] = string.format("%d.%03d (decision log started)", math.floor(stamp / 1000), stamp % 1000)
    else
        print("[ZedWatch] decision log off (Options: Write a decision log)")
    end
end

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
    local ok, writer = false, "the game offers no getFileWriter"
    if getFileWriter then ok, writer = pcall(getFileWriter, Log.PATH, true, true) end
    if not ok or not writer then
        -- (Said once for each reason, so a log that cannot be written never goes unnoticed, nor floods the console.)
        local why = tostring(not ok and writer or "the game refused the file")
        if failed ~= why then
            failed = why
            print("[ZedWatch] decision log: cannot write Zomboid/Lua/" .. Log.PATH .. ": " .. why)
        end
        return
    end
    for _, l in ipairs(lines) do writer:writeln(l) end
    written = written + #lines
    if not wrote then
        -- (The game's writer keeps quiet about a failed write, a full disk say: before the log says its lines are there, a
        -- token written to a small file of its own beside it, written afresh each time, is read back.)
        pcall(function() writer:close() end)
        writer = nil
        -- (The moment in it, so a token left by an earlier session never passes for this one.)
        local token = "ok " .. tostring(getTimestampMs and getTimestampMs() or written) .. " " .. tostring(written)
        local okCheck, check = pcall(getFileWriter, Log.CHECK, true, false)
        if okCheck and check then
            pcall(function() check:writeln(token); check:close() end)
        end
        local okRead, reader = pcall(getFileReader, Log.CHECK, false)
        local back
        if okRead and reader then
            pcall(function() back = reader:readLine() end)
            pcall(function() reader:close() end)
        end
        if back == token then
            wrote, failed = true, nil
            print("[ZedWatch] decision log: first lines written to Zomboid/Lua/" .. Log.PATH)
        else
            local why = "the lines did not reach the file"
            if failed ~= why then
                failed = why
                print("[ZedWatch] decision log: cannot write Zomboid/Lua/" .. Log.PATH .. ": " .. why)
            end
        end
    end
    if writer then
        if written + 1 >= Log.MAX_LINES then writer:writeln("(the decision log is full for this session)") end
        pcall(function() writer:close() end)
    end
end

return Log
