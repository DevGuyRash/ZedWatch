-- ZedWatch score: the objective as numbers, for the player's own play and for ZedWatch's, side by side. Pure Lua
-- over plain tables: no game API.
--
-- "Better than any player" is a claim that can only be checked against a player. So every encounter of a session is
-- tallied, whoever had the controls: an encounter is the stretch during which zombies are after the survivor, and it
-- counts for whoever held the controls for most of it. What is counted is the objective itself (docs/direction.md):
-- hits taken (a hit is a new wound or a sudden drop in health with a zombie at hand that bites or just did: the lab's
-- own rule), zombies killed, and the time it took.
--
--   Score.new() -> tally
--   Score.note(tally, now, obs)   every think step; obs = { engaged (zombies after the survivor), auto (ZedWatch has the
--                                 controls), health, wounds, biting (a zombie at hand bites), kills (this session's, counted
--                                 up) }. Returns the encounter that just ended, if one did.
--   Score.line(tally)             both sides in one line, for the log

local Score = {}

Score.AT_HAND = 2.5      -- tiles: a biting zombie this near is at hand (the lab's rule)
Score.BITE_SECONDS = 1   -- a wound within this long of a bite at hand is that bite's
Score.DROP = 3           -- health lost at once that is a hit and not bleeding

local function side() return { encounters = 0, hit = 0, hits = 0, kills = 0, seconds = 0 } end

function Score.new()
    return { you = side(), zedwatch = side() }
end

function Score.note(sc, now, obs)
    local last = sc.last
    sc.last = { t = now, auto = obs.auto, health = obs.health, wounds = obs.wounds, kills = obs.kills or 0 }
    if obs.biting then sc.biteT = now end
    local e = sc.open
    if not e then
        if (obs.engaged or 0) <= 0 then return nil end
        e = { from = now, auto = 0, manual = 0, hits = 0, kills = 0 }
        sc.open = e
    end
    if last then
        local dt = math.max(0, now - math.max(e.from, last.t))
        if last.auto then e.auto = e.auto + dt else e.manual = e.manual + dt end
        local hurt = (obs.health or 0) < (last.health or 0) - Score.DROP or (obs.wounds or 0) > (last.wounds or 0)
        if hurt and sc.biteT and now - sc.biteT <= Score.BITE_SECONDS then e.hits = e.hits + 1 end
        e.kills = e.kills + math.max(0, (obs.kills or 0) - last.kills)
    end
    if (obs.engaged or 0) > 0 then return nil end
    -- Nobody is after the survivor any more: the encounter is over, and whoever held the controls longer has it.
    sc.open = nil
    e.who = e.auto > e.manual and "zedwatch" or "you"
    e.seconds = now - e.from
    local s = sc[e.who]
    s.encounters, s.hits, s.kills, s.seconds = s.encounters + 1, s.hits + e.hits, s.kills + e.kills, s.seconds + e.seconds
    if e.hits > 0 then s.hit = s.hit + 1 end
    return e
end

local function part(name, s)
    if s.encounters == 0 then return name .. ": no encounters yet" end
    return string.format("%s: %d encounters, %d with a hit (%d hits), %d kills, %.1f min", name, s.encounters, s.hit, s.hits, s.kills, s.seconds / 60)
end

function Score.line(sc)
    return part("you", sc.you) .. " | " .. part("ZedWatch", sc.zedwatch)
end

return Score
