--!nocheck
-- Realistic Basketball autogreen for place 134449897209783.
-- Verified against placeVersion 240 (2026-12-30).
--
-- Hold E like normal for jumpers/layups, or hold Space to dunk. The script
-- notices the game's own shot start inside Movement.SimulatePlayer and releases
-- the matching action (ShootAction for E, BlockAction for Space dunks) 1.5
-- simulation steps before Shot.perfect. InputAction:Fire(false) becomes visible
-- to the game on the following 60 Hz step, so the actual LetGo lands within
-- half a step of centre.
--
-- No remote is fired and no attribute is written. The game grades the shot
-- from its normal input action state. Re-executing this script replaces the
-- previous copy instead of stacking a second hook.

if getgenv().RB_AutoGreen and type(getgenv().RB_AutoGreen.Stop) == "function" then
    pcall(getgenv().RB_AutoGreen.Stop)
end

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local PLACE_ID = 134449897209783
assert(game.PlaceId == PLACE_ID, "RB AutoGreen was built for Realistic Basketball (134449897209783)")

local LocalPlayer = Players.LocalPlayer
local Simulation = ReplicatedStorage:WaitForChild("Simulation")
local Shot = require(Simulation:WaitForChild("Shot"))
local Clips = require(ReplicatedStorage:WaitForChild("Clips"))
local Movement = require(Simulation:WaitForChild("Movement"))

local oldSimulate = Movement.SimulatePlayer
assert(type(oldSimulate) == "function", "Movement.SimulatePlayer is missing; game build may have changed")

-- ReplicatedStorage.Simulation binds this to Hz60. InputAction:Fire(false) is
-- observed by the next simulation step, so firing 1.5 steps before the target
-- puts the actual release on either side of the target within half a step.
local SIM_STEP = 1 / 60
local CALL_LEAD = SIM_STEP * 1.5

-- Humanization: perfect flicks every possession are what the server's
-- "auto green" kick looks at. Releases are placed off center: most land inside
-- the green window, some right at its edge, and a few just past the edge
-- (slightly lower on the meter, never a full early/late brick). The offset,
-- side and band are rerolled every shot, and after a few greens assistance rests.
local GREEN_REST_AFTER_MIN = 4
local GREEN_REST_AFTER_MAX = 6
local GREEN_REST_MIN = 12
local GREEN_REST_MAX = 28
local GREEN_BAND_INSIDE_MIN = 0.25
local GREEN_BAND_INSIDE_MAX = 0.85
local GREEN_BAND_EDGE_MIN = 0.85
local GREEN_BAND_EDGE_MAX = 1.05
local GREEN_BAND_NEAR_MIN = 1.05
local GREEN_BAND_NEAR_MAX = 1.30
local GREEN_NEAR_CAP = 0.036
local GREEN_EDGE_CHANCE = 0.28
local GREEN_NEAR_CHANCE = 0.12
local GREEN_EST_OPEN = 0.62
local GREEN_EST_CONTEST = 0.32
local GREEN_WINDOW_FALLBACK = 0.028

local events = {}
local stats = {
    shots = 0,
    results = 0,
    perfect = 0,
    lastResult = nil,
    lastErr = nil,
    nearEdges = 0,
    rests = 0,
    greenClaims = 0,
}
local state = {
    active = false,
    shotAt = 0,
    target = 0,
    released = false,
    fireCount = 0,
    baselineAt = -1,
    kind = nil,
    plan = nil,
}
local pending = nil
local stopped = false
local paused = false
local rng = Random.new()
local function randRange(a, b)
    return a + (b - a) * rng:NextNumber()
end
local greenState = {
    claims = 0,
    restAfter = rng:NextInteger(GREEN_REST_AFTER_MIN, GREEN_REST_AFTER_MAX),
    streak = 0,
    restUntil = 0,
}

local function numberOr(value, fallback)
    if type(value) == "number" and value == value then
        return value
    end
    return fallback
end

local function record(kind, text)
    local line = string.format("%.3f %s %s", time(), kind, text)
    events[#events + 1] = line
    if #events > 40 then
        table.remove(events, 1)
    end
    pcall(print, "[RB AutoGreen] " .. line)
end

local function findCharacter()
    local character = LocalPlayer.Character
    local hrp = character and character:FindFirstChild("HumanoidRootPart")
    local context = LocalPlayer:FindFirstChild("GameplayContext")
    local sa = context and context:FindFirstChild("ShootAction")
    local ba = context and context:FindFirstChild("BlockAction")
    return hrp, sa, ba
end

local function settleResult(hrp)
    if not pending then
        return
    end
    local resultAt = numberOr(hrp:GetAttribute("ResultAt"), -1)
    local result = hrp:GetAttribute("Result")
    if resultAt > pending.shotAt and resultAt ~= pending.baselineAt and type(result) == "string" and result ~= "" then
        local err = numberOr(hrp:GetAttribute("Err"), 0)
        stats.results += 1
        stats.lastResult = result
        stats.lastErr = err
        if result == "Perfect" then
            stats.perfect += 1
        end
        record("RESULT", string.format("%s err=%+.4f grade=%s kind=%s", result, err, tostring(hrp:GetAttribute("Grade")), tostring(pending.kind)))
        pending = nil
    elseif time() - pending.queuedAt > 2 then
        pending = nil
    end
end

local function queueResult(shotAt, baselineAt, kind)
    pending = { shotAt = shotAt, baselineAt = baselineAt, kind = kind, queuedAt = time() }
end

local function choosePlan(now, isDunk)
    if now < greenState.restUntil then
        return { kind = "manual rest" }
    end
    local dunkWide = if isDunk then numberOr(Shot.Tuning and Shot.Tuning.dunkWide, 1.3) else 1
    local window = numberOr(Shot.window(GREEN_EST_OPEN, GREEN_EST_CONTEST, 0, 0, dunkWide), GREEN_WINDOW_FALLBACK)
    if window <= 0 then
        window = GREEN_WINDOW_FALLBACK
    end
    window = math.clamp(window, 0.005, 0.040)
    local side = if rng:NextNumber() < 0.5 then -1 else 1
    local roll = rng:NextNumber()
    if roll < GREEN_NEAR_CHANCE then
        -- Just past the green edge: slightly early or late, a little lower on
        -- the meter, but never a full off-window brick.
        local offTime = side * math.min(window * randRange(GREEN_BAND_NEAR_MIN, GREEN_BAND_NEAR_MAX), GREEN_NEAR_CAP)
        return { kind = "near", offTime = offTime, window = window }
    end
    if roll < GREEN_NEAR_CHANCE + GREEN_EDGE_CHANCE then
        -- Right at the edge of the green window.
        local offTime = side * window * randRange(GREEN_BAND_EDGE_MIN, GREEN_BAND_EDGE_MAX)
        return { kind = "edge", offTime = offTime, window = window }
    end
    -- Inside the green window, off center.
    local offTime = side * window * randRange(GREEN_BAND_INSIDE_MIN, GREEN_BAND_INSIDE_MAX)
    return { kind = "green", offTime = offTime, window = window }
end

local function consider(player, key)
    local now = time()
    if player ~= LocalPlayer then
        return
    end
    local hrp, sa, ba = findCharacter()
    if hrp ~= key or not sa then
        return
    end

    settleResult(hrp)

    local clipId = hrp:GetAttribute("Clip")
    local item = clipId ~= nil and Clips.list[clipId] or nil
    local t0 = numberOr(hrp:GetAttribute("T0"), 0)
    local shootAt = numberOr(hrp:GetAttribute("ShootAt"), 0)
    local letGo = numberOr(hrp:GetAttribute("LetGo"), 0)
    -- Dunks are the same Shot timing path, but the game reads BlockAction
    -- (Space) instead of ShootAction (E) to decide when the dunk is released.
    local isDunk = item ~= nil and item.kind == "shot"
        and (hrp:GetAttribute("Dunk") == true or Shot.kind(item) == "dunk")
    local shotActive = item ~= nil and item.kind == "shot"
        and shootAt > 0 and letGo == 0 and t0 > 0
        and (not isDunk or ba ~= nil)
    local releaseAction = if isDunk then ba else sa

    if state.active and (not shotActive or shootAt ~= state.shotAt) then
        if letGo > 0 then
            queueResult(state.shotAt, state.baselineAt, state.kind)
        end
        state.active = false
    end

    if not shotActive then
        return
    end

    local beat = numberOr(LocalPlayer:GetAttribute("Beat"), 0)
    local perfect = Shot.perfect(item, t0, shootAt, beat)
    if type(perfect) ~= "number" or perfect ~= perfect then
        return
    end

    if not state.active then
        local plan = choosePlan(now, isDunk)
        local target = perfect + (plan.offTime or 0) - CALL_LEAD
        if type(target) ~= "number" or target ~= target then
            return
        end
        state.active = true
        state.shotAt = shootAt
        state.target = target
        state.released = false
        state.fireAt = 0
        state.fireCount = 0
        state.isDunk = isDunk
        state.kind = plan.kind
        state.plan = plan
        state.actionName = if isDunk then "BlockAction" else "ShootAction"
        state.baselineAt = numberOr(hrp:GetAttribute("ResultAt"), -1)
        stats.shots += 1
        if plan.kind == "manual rest" then
            state.released = true
            record("HOLD", string.format("%s clip=%s manual until %.1f", state.actionName, tostring(item.name or clipId), greenState.restUntil))
        else
            record("ARM", string.format("%s clip=%s %s off=%+.4f win=%.4f callAt=%.4f perfect=%.4f",
                state.actionName, tostring(item.name or clipId), plan.kind, plan.offTime, plan.window, target, perfect))
        end
    else
        state.target = perfect + (state.plan.offTime or 0) - CALL_LEAD
    end

    if state.kind == "manual rest" then
        return
    end

    -- Fire once at the call time; if the action state somehow did not reach the
    -- game (no LetGo after two steps), retry until the shot leaves this state.
    local retry = state.released and now - state.fireAt >= SIM_STEP * 2.5
    if now >= state.target and (not state.released or retry) then
        local firstAttempt = not state.released
        local ok, err = pcall(function()
            releaseAction:Fire(false)
        end)
        state.released = true
        state.fireAt = now
        state.fireCount += 1
        if firstAttempt and ok then
            local plan = state.plan
            if state.kind == "green" or state.kind == "edge" then
                greenState.claims += 1
                greenState.streak += 1
                stats.greenClaims = greenState.claims
                if greenState.claims >= greenState.restAfter then
                    local rest = randRange(GREEN_REST_MIN, GREEN_REST_MAX)
                    greenState.restUntil = now + rest
                    greenState.claims = 0
                    greenState.restAfter = rng:NextInteger(GREEN_REST_AFTER_MIN, GREEN_REST_AFTER_MAX)
                    stats.rests += 1
                    record("REST", string.format("auto assist paused for %.1fs", rest))
                end
            else
                greenState.streak = 0
                stats.nearEdges += 1
            end
            record("RELEASE", string.format("%s off=%+.4f fired=%s err=%s claims=%d streak=%d",
                state.kind, plan.offTime, tostring(ok), tostring(err), stats.greenClaims or 0,
                greenState.streak))
        end
    end
end

local function hookedSimulate(player, key, parent, dt)
    if not stopped and not paused then
        local ok, err = pcall(consider, player, key)
        if not ok then
            stopped = true
            record("ERROR", "autogreen disabled: " .. tostring(err))
        end
    end
    return oldSimulate(player, key, parent, dt)
end

Movement.SimulatePlayer = hookedSimulate

local api = {}
api.PlaceId = PLACE_ID
api.Stats = stats
api.Events = events

function api.Status()
    local parts = {
        string.format("shots=%d perfect=%d/%d claims=%d near=%d rests=%d", stats.shots, stats.perfect, stats.results, stats.greenClaims or 0, stats.nearEdges, stats.rests),
        string.format("active=%s released=%s target=%.4f", tostring(state.active), tostring(state.released), state.target),
        string.format("last=%s err=%s", tostring(stats.lastResult), tostring(stats.lastErr)),
    }
    if paused then
        parts[#parts + 1] = "PAUSED"
    end
    if stopped then
        parts[#parts + 1] = "STOPPED"
    end
    return table.concat(parts, " | ")
end

-- Pause only skips the autogreen logic; the wrapper stays installed so a later
-- Resume does not need to stack another hook.
function api.Pause()
    paused = true
end

function api.Resume()
    paused = false
end

function api.Stop()
    if stopped and Movement.SimulatePlayer ~= hookedSimulate then
        return
    end
    stopped = true
    if Movement.SimulatePlayer == hookedSimulate then
        Movement.SimulatePlayer = oldSimulate
    end
    if getgenv().RB_AutoGreen == api then
        getgenv().RB_AutoGreen = nil
    end
end

getgenv().RB_AutoGreen = api
record("READY", "hold E to shoot or Space to dunk; humanized release near the green window with varied offsets and rests")
