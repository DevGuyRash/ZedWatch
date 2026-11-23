-- Run the arena: every scenario (or those whose name contains ARGS[1]), each for ARGS[3]
-- rounds (default: the baseline's; see Arena.variant) from round ARGS[4] (default 0), one
-- line per scenario and a summary. With the baseline's rounds from round 0 it is a ratchet:
-- it exits with an error when a scenario survives fewer rounds than baseline.lua records.
-- Any other selection (replaying one round, say) fails on any round not survived.
local Arena = require "Arena"
local scenarios = require "scenarios"
local baseline = require "baseline"

local filter = ARGS and ARGS[1]
local mode = ARGS and ARGS[2] or ""
local trace = (mode == "trace" and true) or ((mode == "steps" or mode == "explain") and mode) or nil
local rounds = math.max(1, tonumber(ARGS and ARGS[3] or "") or baseline.rounds)
local first = tonumber(ARGS and ARGS[4] or "") or 0
local ratchet = rounds == baseline.rounds and first == 0
local above = {}
local total, survivedTotal, failed = 0, 0, {}
for _, sc in ipairs(scenarios) do
    if not filter or filter == "" or sc.name:find(filter, 1, true) then
        local survived, bites, kills, spawned, falls, bumps, decisions, ms, p95, max = 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
        local firsts, lost, fp = {}, {}, 0
        local profile
        for r = first, first + rounds - 1 do
            local v = Arena.variant(sc, r)
            v.trace = trace
            local res = Arena.run(v)
            profile = res.profile
            total = total + 1
            if res.survived then
                survived = survived + 1
                survivedTotal = survivedTotal + 1
            else
                lost[#lost + 1] = tostring(r)
                if res.firstBite then firsts[#firsts + 1] = res.firstBite end
            end
            bites, kills, spawned = bites + res.bites, kills + res.kills, spawned + res.spawned
            falls, bumps, decisions = falls + res.falls, bumps + res.bumps, decisions + res.decisions
            ms = ms + res.msMean * res.decisions
            if res.msP95 > p95 then p95 = res.msP95 end
            if res.msMax > max then max = res.msMax end
            fp = (fp * 131 + res.fingerprint) % 1000000007
        end
        table.sort(firsts)
        print(string.format("ARENA %-22s %-6s %3d/%-3d survived bites=%d%s kills=%d/%d falls=%d bumps=%d decisions=%d ms=%.1f p95=%.1f max=%.1f fp=%d%s",
            sc.name, profile, survived, rounds, bites, firsts[1] and string.format(" first=%.1fs", firsts[1]) or "",
            kills, spawned, falls, bumps, decisions, decisions > 0 and ms / decisions or 0, p95, max, fp,
            #lost > 0 and (" lost=" .. table.concat(lost, ",")) or ""))
        local floor = ratchet and (baseline.survived[sc.name] or rounds) or rounds
        if survived < floor then
            failed[#failed + 1] = ratchet and string.format("%s (%d, recorded %d)", sc.name, survived, floor) or sc.name
        elseif ratchet and survived > floor then
            above[#above + 1] = string.format("%s (%d, recorded %d)", sc.name, survived, floor)
        end
    end
end
print(string.format("ARENA %d/%d survived", survivedTotal, total))
if #above > 0 then print("ARENA above the recorded baseline (raise it in tests/arena/baseline.lua): " .. table.concat(above, ", ")) end
if #failed > 0 then error((ratchet and "below the recorded baseline: " or "not survived: ") .. table.concat(failed, ", "), 0) end
