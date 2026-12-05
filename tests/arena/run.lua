-- Run the arena: every scenario (or those whose name contains ARGS[1]), each for ARGS[3]
-- rounds (default: the baseline's; see Arena.variant) from round ARGS[4] (default 0), one
-- line per scenario and a summary. With the baseline's rounds from round 0 it is a ratchet:
-- it exits with an error when a scenario survives fewer rounds than baseline.lua records.
-- Any other selection (replaying one round, say) fails on any round not survived. ARGS[5]
-- names a game weapon to fight every armed scenario with, or is "classes" for a weapon sweep;
-- ARGS[6] is the hunt's round count; ARGS[7] sets candidate constants (tunable.lua), and
-- ARGS[2] = "tunables" lists the tunable constants with their values and ranges.
local Arena = require "Arena"
-- ARGS[8] names another module of scenarios to play (`zw-lab replay`: the game's own moments).
local scenarios = require((ARGS and ARGS[8] and ARGS[8] ~= "") and ARGS[8] or "scenarios")
local baseline = require "baseline"
-- Arrangements the hunt found (`zw-lab arena --hunt N`), played on every ratchet run.
local okHunted, hunted = pcall(require, "hunted")
if not okHunted or type(hunted) ~= "table" then hunted = {} end

local filter = ARGS and ARGS[1]
local mode = ARGS and ARGS[2] or ""
local trace = (mode == "trace" and true) or ((mode == "steps" or mode == "explain") and mode) or nil
local rounds = math.max(1, tonumber(ARGS and ARGS[3] or "") or baseline.rounds)
local first = tonumber(ARGS and ARGS[4] or "") or 0
local weaponArg = ARGS and ARGS[5] or ""
local hunt = tonumber(ARGS and ARGS[6] or "") or 0
-- ZedWatch's own constants set to candidate values for `zw-lab tune` ("path=value;...", only
-- those tunable.lua lists), before the first fight: the guard below then holds them fixed.
local Tunable = require "tunable"
local tuned = Tunable.apply(ARGS and ARGS[7] or "")
if mode == "tunables" then
    for _, t in ipairs(Tunable.LIST) do
        print(string.format("TUNABLE %s %s %s %s %s", t.path, tostring(Tunable.get(t.path)), tostring(t.min), tostring(t.max),
            t.scale and "scale" or tostring(t.step)))
    end
    return
end
-- Every fight must leave the shared modules as it found them (Arena.checkShared).
local shared = Arena.sharedState()
local ratchet = rounds == baseline.rounds and first == 0 and weaponArg == "" and hunt == 0 and tuned == 0

local function byName(name)
    for _, sc in ipairs(scenarios) do if sc.name == name then return sc end end
end

-- The hunt: play `hunt` rounds past the recorded ones for every doomsday scenario (or those
-- matching the filter) and name each one lost, for the lab to keep in hunted.lua.
if hunt > 0 then
    local found, played = 0, 0
    for _, sc in ipairs(scenarios) do
        if (not filter or filter == "" or sc.name:find(filter, 1, true)) and (sc.profile or "doom") == "doom" then
            for r = baseline.rounds, baseline.rounds + hunt - 1 do
                local res = Arena.run(Arena.variant(sc, r))
                Arena.checkShared(shared, Arena.sharedState(), sc.name .. " round " .. r)
                played = played + 1
                if not res.survived then
                    found = found + 1
                    print(string.format("HUNTED %s %d first=%.1f bites=%d", sc.name, r, res.firstBite or -1, res.bites))
                end
            end
        end
    end
    print(string.format("ARENA hunt: %d of %d new rounds lost", found, played))
    return
end
local above = {}

-- A weapon sweep: every class of game weapon (Arena.weaponClasses) through the weapon checks,
-- or only the classes whose type contains the filter. Reports each class and each type.
if weaponArg == "classes" then
    local checks = {}
    for _, name in ipairs(scenarios.weaponChecks) do
        for _, sc in ipairs(scenarios) do if sc.name == name then checks[#checks + 1] = sc end end
    end
    local sweepRounds = math.max(1, tonumber(ARGS and ARGS[3] or "") or 2)
    local byType, lostAll, totalAll, survivedAll = {}, {}, 0, 0
    for _, class in ipairs(Arena.weaponClasses()) do
        local w = Arena.weapon(class.weapon)
        if not filter or filter == "" or w.weaponType:find(filter, 1, true) then
            local survived, total, kills, lost = 0, 0, 0, {}
            for _, sc in ipairs(checks) do
                for r = first, first + sweepRounds - 1 do
                    local v = Arena.variant(sc, r)
                    local copy = {}
                    for k, val in pairs(v) do copy[k] = val end
                    copy.weapon = class.weapon
                    local res = Arena.run(copy)
                    Arena.checkShared(shared, Arena.sharedState(), sc.name .. " with " .. class.weapon)
                    total = total + 1
                    kills = kills + res.kills
                    if res.survived then survived = survived + 1 else lost[#lost + 1] = sc.name .. "#" .. r end
                end
            end
            local t = byType[w.weaponType] or { survived = 0, total = 0, classes = 0 }
            t.survived, t.total, t.classes = t.survived + survived, t.total + total, t.classes + 1
            byType[w.weaponType] = t
            totalAll, survivedAll = totalAll + total, survivedAll + survived
            print(string.format("WEAPON %-24s %-8s reach=%.2f least=%.2f cone=%.2f hits=%d speed=%.2f dmg=%.2f class of %d: %d/%d survived kills=%d%s",
                class.weapon, w.weaponType, w.range, w.minRange, w.angle, w.hits, w.baseSpeed, w.damage, #class.members,
                survived, total, kills, #lost > 0 and (" lost=" .. table.concat(lost, ",")) or ""))
            if #lost > 0 then lostAll[#lostAll + 1] = class.weapon end
        end
    end
    local types = {}
    for ty in pairs(byType) do types[#types + 1] = ty end
    table.sort(types)
    for _, ty in ipairs(types) do
        local t = byType[ty]
        print(string.format("WEAPON type %-8s %d classes: %d/%d survived", ty, t.classes, t.survived, t.total))
    end
    print(string.format("ARENA %d/%d survived across the weapon sweep", survivedAll, totalAll))
    return
end
local total, survivedTotal, failed = 0, 0, {}
local bitesAll, bittenRounds, killsAll, spawnedAll = 0, 0, 0, 0
-- (Run by several workers at once, each in an interpreter of its own: `claim` is the runner's, true for the first
-- worker to ask for a name, so that each scenario is played once, by whichever worker is free; each worker then gives
-- its share of the totals, and the lab adds them up.)
local function mine(name) return not claim or claim(name) end
for _, sc in ipairs(scenarios) do
    if (not filter or filter == "" or sc.name:find(filter, 1, true)) and mine(sc.name) then
        local survived, bites, kills, spawned, falls, bumps, decisions, ms, p95, max = 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
        local firsts, lost, fp = {}, {}, 0
        local plans, planMs = 0, 0
        local profile
        for r = first, first + rounds - 1 do
            local v = Arena.variant(sc, r)
            v.trace = trace
            -- One game weapon in every armed scenario.
            if weaponArg ~= "" and v.weapon ~= "hands" then
                local copy = {}
                for k, val in pairs(v) do copy[k] = val end
                copy.weapon = weaponArg
                v = copy
            end
            local res = Arena.run(v)
            Arena.checkShared(shared, Arena.sharedState(), sc.name .. " round " .. r)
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
            bitesAll, killsAll, spawnedAll = bitesAll + res.bites, killsAll + res.kills, spawnedAll + res.spawned
            if res.bites > 0 then bittenRounds = bittenRounds + 1 end
            falls, bumps, decisions = falls + res.falls, bumps + res.bumps, decisions + res.decisions
            ms = ms + res.msMean * res.decisions
            plans, planMs = plans + res.plans, planMs + res.planMs
            if res.msP95 > p95 then p95 = res.msP95 end
            if res.msMax > max then max = res.msMax end
            fp = (fp * 131 + res.fingerprint) % 1000000007
        end
        table.sort(firsts)
        print(string.format("ARENA %-22s %-6s %3d/%-3d survived bites=%d%s kills=%d/%d falls=%d bumps=%d decisions=%d ms=%.1f p95=%.1f max=%.1f plan-ms=%.1f fp=%d%s",
            sc.name, profile, survived, rounds, bites, firsts[1] and string.format(" first=%.1fs", firsts[1]) or "",
            kills, spawned, falls, bumps, decisions, decisions > 0 and ms / decisions or 0, p95, max, plans > 0 and planMs / plans or 0, fp,
            #lost > 0 and (" lost=" .. table.concat(lost, ",")) or ""))
        local floor = ratchet and (baseline.survived[sc.name] or rounds) or rounds
        if survived < floor then
            failed[#failed + 1] = ratchet and string.format("%s (%d, recorded %d)", sc.name, survived, floor) or sc.name
        elseif ratchet and survived > floor then
            above[#above + 1] = string.format("%s (%d, recorded %d)", sc.name, survived, floor)
        end
    end
end
-- The hunted rounds: open targets until survived; once recorded as survived, a lost one fails.
if ratchet and #hunted > 0 and mine("hunted rounds") then
    local kept, played, now = 0, 0, {}
    for _, h in ipairs(hunted) do
        local sc = byName(h.scenario)
        if sc and (not filter or filter == "" or sc.name:find(filter, 1, true)) then
            played = played + 1
            local res = Arena.run(Arena.variant(sc, h.round))
            Arena.checkShared(shared, Arena.sharedState(), sc.name .. " hunted round " .. h.round)
            if res.survived then kept = kept + 1 end
            if res.survived and not h.survived then now[#now + 1] = h.scenario .. "#" .. h.round end
            if not res.survived and h.survived then failed[#failed + 1] = string.format("%s (hunted round %d, recorded survived)", h.scenario, h.round) end
        end
    end
    print(string.format("ARENA hunted rounds: %d/%d survived", kept, played))
    if #now > 0 then above[#above + 1] = "hunted rounds now survived (mark them in tests/arena/hunted.lua): " .. table.concat(now, ", ") end
end
if claim then
    print(string.format("ARENA part survived=%d total=%d bites=%d bitten=%d kills=%d spawned=%d ratchet=%s", survivedTotal, total,
        bitesAll, bittenRounds, killsAll, spawnedAll, tostring(ratchet and true or false)))
    for _, a in ipairs(above) do print("ARENA part-above " .. a) end
    for _, f in ipairs(failed) do print("ARENA part-failed " .. f) end
    return
end
-- The scoreboard: the objective as numbers (docs/direction.md): bites, what was removed of what came, and how long a round took.
print(string.format("ARENA score: %d bites in %d of %d rounds, %d of %d zombies killed (%.0f%%)", bitesAll, bittenRounds, total, killsAll, spawnedAll,
    spawnedAll > 0 and 100 * killsAll / spawnedAll or 0))
print(string.format("ARENA %d/%d survived", survivedTotal, total))
if #above > 0 then print("ARENA above the recorded baseline (raise it in tests/arena/baseline.lua): " .. table.concat(above, ", ")) end
if #failed > 0 then error((ratchet and "below the recorded baseline: " or "not survived: ") .. table.concat(failed, ", "), 0) end
