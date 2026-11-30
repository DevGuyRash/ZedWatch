-- ZedWatch activation policy: when to take control, when only to assist. Pure Lua.
--
-- input = {
--   level, minTtc, engaged (count), coverage, endurance,
--   activity  = "asleep" | "afk" | "sitting" | "seated" (in a car at rest) | "busy" | "idle" | "moving" | "fighting"
--               | "driving" (a car moving, or at its controls with the engine running),
--   sinceReclaim = seconds since the user explicitly took control back (nil if never),
-- }
-- opts = { autoLevel = 0..3, fightTakeover = bool, assist = bool, reclaimCooldown = seconds }
--
-- autoLevel 0: never take over automatically (manual activation and warnings only)
--           1: only when the survivor is asleep or the player is away from the keyboard
--           2: also while sitting, busy with any stationary action, or standing idle (default)
--           3: also when the player is moving but danger is imminent
-- Activities are detected generically (any timed action, any seat), never by mod or action name.

local Threat = require "ZedWatch/Threat"

local Trigger = {}

-- Short enough to read in the closed combo box (about 150 px); explained in a description.
Trigger.LEVELS = { "Never", "Asleep or away", "Busy/sitting/idle", "Any danger" }

-- Seconds of lead time each activity needs before a threat arrives: standing up from a
-- chair or waking takes longer than stepping out of a task.
Trigger.LEAD = { asleep = 1e9, afk = 1e9, sitting = 14, busy = 11, idle = 7, moving = 2.5 }
Trigger.MIN_LEVEL = { asleep = 1, afk = 1, sitting = 2, busy = 2, idle = 2, moving = 3 }
-- (Seated in a car at rest is sitting: how soon anything is at the survivor counts what its seat holds, Threat's carFor.)
Trigger.LEAD.seated, Trigger.MIN_LEVEL.seated = Trigger.LEAD.sitting, Trigger.MIN_LEVEL.sitting

function Trigger.evaluate(input, opts)
    local result = { engage = false, assist = false, reason = "calm" }
    local activity = input.activity
    if activity == "driving" then
        result.reason = "driving"
        return result
    end
    local threatened = input.level >= Threat.THREAT
    if threatened and opts.assist then result.assist = true end
    if not threatened then return result end

    if activity == "fighting" then
        -- A fighter keeps control. With the emergency option, an overwhelmed fighter is
        -- pulled out: nearly surrounded and either exhausted or already in contact.
        local overwhelmed = input.level >= Threat.CRITICAL and (input.coverage or 0) >= 0.6
            and ((input.endurance or 1) < 0.25 or input.engaged >= 4)
        if opts.fightTakeover and overwhelmed and opts.autoLevel >= 2 then
            result.engage, result.reason = true, "overwhelmed while fighting"
        else
            result.reason = "assisting fight"
        end
        return result
    end

    local needed = Trigger.MIN_LEVEL[activity] or 2
    if opts.autoLevel < needed then
        result.reason = "auto takeover not enabled for " .. tostring(activity)
        return result
    end
    local away = activity == "asleep" or activity == "afk"
    if input.sinceReclaim and input.sinceReclaim < (opts.reclaimCooldown or 20) and not away then
        result.reason = "player recently took control"
        return result
    end
    -- Being encircled leaves fewer ways out the longer we wait: stretch the lead time.
    local lead = (Trigger.LEAD[activity] or 7) * (1 + 2 * (input.enclosure or 0))
    if input.minTtc <= lead or (activity == "moving" and input.level >= Threat.DANGER) then
        result.engage = true
        result.reason = string.format("%s with threat %.1fs away", activity, math.min(input.minTtc, 999))
    else
        result.reason = string.format("watching (%s, %.1fs)", activity, math.min(input.minTtc, 999))
    end
    return result
end

return Trigger
