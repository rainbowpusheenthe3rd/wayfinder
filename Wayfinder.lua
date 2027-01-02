-- Wayfinder: a see-through 3D arrow that walks a run of waypoints.
--
-- Runs come from Route.lua (written by `wowmarket wayfinder` from runs/*.json), so a new run needs only a /reload.
-- Progress and fixes are saved per run and per step id, so they survive edits. Talking to a trainer near a step
-- saves where they really stand, and closing their window moves on to the next step.
--
-- Direction comes from world positions (C_Map.GetWorldPosFromMapPos) for the player and the waypoint, so it
-- works across zones on one continent. World x grows north and y grows west; GetPlayerFacing is 0 facing north,
-- growing counter-clockwise, so the bearing relative to where you face is (bearing to target) - (facing), also
-- counter-clockwise. The arrow is a 3D arrow on the ground pre-rendered at FRAMES angles in that same sense
-- (tools/wayfinder_textures.py); the frame nearest the bearing is shown. Each step also sets Blizzard's own map
-- pin, which draws the in-world marker. On another continent there is no direction; the text says where to go.
--
-- Two live modes stand beside the runs (/wf mode, or the run menu), each worked out in game from where you stand:
-- Quest mode walks your quest log's objectives on this continent, and Gather mode walks the herb and ore spots
-- known for your zone. Both are the shortest open tour by nearest neighbour and 2-opt (Tour.lua): the most
-- efficient walk by distance, not the order a quest guide would give.

local ADDON, ns = ...

local ARROW = "Interface\\AddOns\\Wayfinder\\arrow"
local EDGE = "Interface\\AddOns\\Wayfinder\\edge"   -- the 1px rim just outside the arrow, per frame
-- Night elves get a wisp instead (tools/wisp_textures.py: same frames and camera as the arrow): a glowing head
-- leading the way with a comet tail behind, blended as light, breathing, with motes circling it. /wf wisp toggles.
local WISP = "Interface\\AddOns\\Wayfinder\\wisp"
local MOTE = "Interface\\AddOns\\Wayfinder\\mote"
-- Folded all the way down, an orc follows a bone that turns to point the way (tools/bone_texture.py; the
-- war-paint chevron marks its pointing end). Night elves keep the wisp; everyone else keeps the arrow.
local BONE = "Interface\\AddOns\\Wayfinder\\tusk"   -- a boar tusk (tools/tusk_texture.py); the first bone read as something else
local WISP_ALPHA, MOTES = 0.85, 4
local ALPHA, HOVER_ALPHA = 0.5, 1.0                 -- see the world through it; solid while the mouse is on it
local SIZE = 84
local FRAMES, COLS = 64, 8                         -- the sprite sheets: COLS x COLS frames
local ARRIVE_YARDS = 6
local TRAINER_YARDS = 150                          -- a trainer this close to a step is that step's trainer
local GATHER_YARDS, GATHER_AHEAD = 80, 12          -- gather: a spot this close is done (80, not 30: from there the minimap shows whether a herb or vein has spawned, 28 Nov); look this far ahead
local TICK = 0.05

local db
local frame, arrow, shadow, title, learn, info, nextButton, runButton, catchButton, who, modeButton, bone
local motes = {}
local pinned, trainerStep, lastSpot
local Announce, CatchLine  -- defined below, used by Update
local seen = {}  -- run id -> how many of its item you had last tick, to announce each one you gather

-- the game's own peon voice lines (FileDataIDs; Sound/Creature/Peon). "Work, work" and "Work complete" are
-- confirmed by two addons (Skillet, Questie), the rest by one (a WoW streaming theme's credits).
local PEON = {
    chop = { 558147, 558140, 558139, 558136, 558138 },  -- Work work, Okie dokie, Be happy to, I can do that, I'll try
    done = { 558132 }, ready = { 558137 },             -- Work complete; Ready to work
    what = { 558143, 558135 },                         -- What you want? Something need doing?
    pissed = { 558146 },                               -- Me not that kind of orc!
}
-- Warcraft III's peasant (Sound/Creature/Peasant, from wowdev's listfile): yes, yes-attack, ready, what, pissed
local PEASANT = {
    chop = { 558119, 558124, 558125, 558123, 558117, 558126 }, done = { 558118 }, ready = { 558118 },
    what = { 558128, 558127, 558120 }, pissed = { 558122 },
}
-- Every race has its worker: orcs the peon, humans the peasant, the rest their own NPCs' voice (Voices.lua):
-- greetings for "what" and "ready", farewells for "chop" and "done", and the lines for being clicked too often.
-- db.voice overrides it: "peon", "peasant" or nil (your race). The grievance goes to the race's leader.
local WORKER = {
    Orc = { "Peon", "the Warchief", "Zug zug." }, Troll = { "Peon", "the Warchief", "Zug zug." },
    Tauren = { "Peon", "the Warchief", "Zug zug." }, Scourge = { "Peon", "the Warchief", "Zug zug." },
    BloodElf = { "Peon", "the Warchief", "Zug zug." },
    Human = { "Peasant", "the King", "Job's done." }, Dwarf = { "Peasant", "King Magni", "Aye." },
    Gnome = { "Peasant", "High Tinker Mekkatorque", "Have you tried turning it off and on again?" },
    NightElf = { "Wisp", "High Priestess Tyrande", "Elune be with you." },
    Draenei = { "Worker", "Prophet Velen", "The Light guides you." },
}
local function Race() return select(2, UnitRace("player")) or "Orc" end
local function Lines()
    local race = Race()
    local v = db.voice or (race == "Orc" and "peon") or (race == "Human" and "peasant") or nil
    if v == "peon" then return PEON end
    if v == "peasant" then return PEASANT end
    local npc = ns.VOICES and ns.VOICES[race .. (UnitSex("player") or 2)]
    if not npc then return PEON end
    return { chop = npc.go, done = npc.go, ready = npc.what, what = npc.what, pissed = npc.pissed }
end
local function Voice(role)
    local ids = Lines()[role]
    if db.sound ~= false and PlaySoundFile and ids and #ids > 0 then PlaySoundFile(ids[math.random(#ids)], "Master") end
end
local function Worker()
    return unpack(WORKER[Race()] or WORKER.Orc)
end

-- Lae'zel narrates the lumberjacking: empty trees (rarely, never more than one a minute) and milestones
local function Laezel(msg)
    DEFAULT_CHAT_FRAME:AddMessage("|cffd4a017Lae'zel|r: " .. msg)
end
local EMPTY = {
    "An empty tree. You flew all this way for bark, istik.",
    "The tree is gone. It heard you coming.",
    "You stare at a tree. The tree stares back. Neither of you impresses me.",
    "Even the forest rejects you. Good. Rejection builds character.",
    "Nothing. I have killed for less.",
    "Someone was here first. Find them. Make an example of them.",
}
local MILESTONE = {
    { 0.25, "A quarter. A githyanki hatchling chops faster. With its teeth." },
    { 0.5, "Half. Do not expect praise. Praise is for the finished." },
    { 0.75, "Three quarters. Tsk'va. ...Forget I said that." },
}
-- the worker's grievances, kept across sessions, and how their leader handles them (%1$s worker, %2$s leader, %3$s reply)
local GRIEVANCE = {
    "%1$s has filed a grievance with %2$s.",
    "Grievance escalated. The office of %2$s has acknowledged receipt.",
    "%2$s has reviewed the grievance and responded: \"%3$s\" Case closed.",
}
local trip = {}  -- run id -> this session's spots, empty spots and lumber, for the report card
local quipAt, spotHave = -60, {}
local pokes, pokeAt = 0, -10

-- clicking the arrow pokes the peon, and he has limits
local function Poke()
    local now = GetTime()
    if now - pokeAt > 4 then pokes = 0 end
    pokes, pokeAt = pokes + 1, now
    if pokes >= 6 then
        Voice("pissed")
        db.grievances = (db.grievances or 0) + 1
        local g = db.grievances
        local who, boss, reply = Worker()
        local msg = GRIEVANCE[g] and GRIEVANCE[g]:gsub("%%1%$s", who):gsub("%%2%$s", boss):gsub("%%3%$s", reply)
            or ("%s has filed grievance #%d. %s has stopped opening the mail."):format(who, g, boss:gsub("^%l", string.upper))
        DEFAULT_CHAT_FRAME:AddMessage("|cff66ccffWayfinder|r: " .. msg:gsub("^%l", string.upper))
        pokes = 0
    elseif pokes >= 3 then
        Voice("chop")
    else
        Voice("what")
    end
end

-- how many of a gather run's item you have: bags, bank, reagent bag and Warband bank
local function Have(run)
    if run.item and C_Item and C_Item.GetItemCount then
        return C_Item.GetItemCount(run.item, true, false, true, true)
    end
end

local function Print(msg)
    DEFAULT_CHAT_FRAME:AddMessage("|cff66ccffWayfinder|r: " .. msg)
end

--- Whether a value is one the game keeps secret (in combat, on newer clients); false where there are none.
-- Args:
--   v: any value.
-- Returns:
--   True if the value can't be read or compared.
local function Secret(v)
    return issecretvalue ~= nil and issecretvalue(v) or false
end

local function Pack(ok, ...) if ok then return ... end end

--- Call a game function if it exists, without letting it throw.
-- Args:
--   f: the function, or nil where this client lacks it.
--   ...: its arguments.
-- Returns:
--   What it returns, or nothing if it's missing or errors.
local function Call(f, ...)
    if type(f) == "function" then return Pack(pcall(f, ...)) end
end

-- Runs ------------------------------------------------------------------------------------------------------

-- the live modes' runs: their steps are worked out in game from where you stand (Live, below)
local LIVE = {
    quest = { id = "live-quest", name = "Quest mode", live = "quest", steps = {} },
    gather = { id = "live-gather", name = "Gather mode", live = "gather", mode = "gather", steps = {} },
}

local function Runs()
    local out = {}
    if db.catchup and #db.catchup.steps > 0 then out[1] = db.catchup end
    local me = UnitName("player")
    for _, r in ipairs(ns.RUNS or {}) do
        -- another character's run isn't offered here, nor a nodes-only list (Gather mode's spots, not a run)
        if (not r.char or r.char == me) and not r.nodes then out[#out + 1] = r end
    end
    if #db.custom.steps > 0 then out[#out + 1] = db.custom end
    return out
end

local function ActiveRun()
    if db.mode and LIVE[db.mode] then return LIVE[db.mode] end
    local runs = Runs()
    for _, r in ipairs(runs) do
        if r.id == db.active then return r end
    end
    db.active = runs[1] and runs[1].id
    return runs[1]
end

-- A quest step with no coordinates (a today run written before its quest's place was saved) is found live, as
-- Quest mode finds quests: the quest's pin on the step's own map, then the game's next waypoint for it. Without
-- this the arrow had nothing to point at and Wayfinder looked switched off (1 Dec 2026). Looked up again every
-- few seconds, as Steps runs every frame.
local QUEST_PLACE_GAP = 5
local questPlace = {}

--- Where a quest points now, or nil.
-- Args:
--   id: the quest id.
--   map: the map to look on first (the step's own).
-- Returns:
--   map, x, y in map percent, or nothing.
local function QuestPlace(id, map)
    local c = questPlace[id]
    if c and GetTime() - c.at < QUEST_PLACE_GAP then return c.map, c.x, c.y end
    local Q, w = C_QuestLog, nil
    local pois = Q and map and Call(Q.GetQuestsOnMap, map)
    for _, p in ipairs(type(pois) == "table" and pois or {}) do
        if p.questID == id and not p.isQuestStart and p.x and p.y and not (Secret(p.x) or Secret(p.y)) then
            w = { map = map, x = p.x, y = p.y }
            break
        end
    end
    if not w and Q then
        local m, x, y = Call(Q.GetNextWaypoint, id)
        if m and x and y and not (Secret(m) or Secret(x) or Secret(y)) then w = { map = m, x = x, y = y } end
    end
    questPlace[id] = { at = GetTime(), map = w and w.map, x = w and w.x * 100, y = w and w.y * 100 }
    if w then return w.map, w.x * 100, w.y * 100 end
end

-- the run's steps for this character's faction, with saved fixes applied, and live places for quest steps
-- that came without coordinates
local function Steps(run)
    local faction = UnitFactionGroup("player")
    local fixes = db.fixes[run.id] or {}
    local out = {}
    for _, s in ipairs(run.steps) do
        if not s.faction or s.faction == faction then
            local f = fixes[s.id]
            local qid = not f and not s.x and tonumber((s.id or ""):match("^q(%d+)$"))
            local m, x, y
            if qid then m, x, y = QuestPlace(qid, s.map) end
            if f then
                out[#out + 1] = setmetatable({ map = f.map, x = f.x, y = f.y }, { __index = s })
            elseif x then
                out[#out + 1] = setmetatable({ map = m, x = x, y = y }, { __index = s })
            else
                out[#out + 1] = s
            end
        end
    end
    return out
end

-- current step, its number, the count; nil step when the run is done
local function Current()
    local run = ActiveRun()
    if not run then return end
    local steps = Steps(run)
    local at = db.at[run.id]
    if at == "done" then return nil, #steps + 1, #steps, run end
    for n, s in ipairs(steps) do
        if s.id == at then return s, n, #steps, run end
    end
    return steps[1], 1, #steps, run
end

local function SetAt(run, step) db.at[run.id] = step and step.id or "done" end

-- Position --------------------------------------------------------------------------------------------------

local function World(mapID, x, y)
    if not (mapID and x and y) or Secret(mapID) or Secret(x) or Secret(y) then return end
    local cont, pos = C_Map.GetWorldPosFromMapPos(mapID, CreateVector2D(x, y))
    if cont and pos and not (Secret(cont) or Secret(pos.x) or Secret(pos.y)) then return cont, pos.x, pos.y end
end

local function PlayerWorld()
    local mapID = C_Map.GetBestMapForUnit("player")
    if not mapID or Secret(mapID) then return end
    local p = C_Map.GetPlayerMapPosition(mapID, "player")
    if not p then return end
    local px, py = p:GetXY()
    return World(mapID, px, py)
end

-- yards from you to a step on your continent, with the north and west differences; nil elsewhere
local function Yards(step)
    if not step.x then return end
    local tc, tx, ty = World(step.map, step.x / 100, step.y / 100)
    local pc, px, py = PlayerWorld()
    if tc and pc and tc == pc then
        local dN, dW = tx - px, ty - py
        return math.sqrt(dN * dN + dW * dW), dN, dW
    end
end

--- Remembers which floor of a cave you're on through a reload, where one floor lies over another.
-- Args:
--   cont, px, py: where you are.
function ns.KeepFloor(cont, px, py)
    if not ns.Path.Floor then return end
    local f = db.floor
    if not ns.floorKnown then
        ns.floorKnown = true
        if f and f.cont == cont and (f.x - px) ^ 2 + (f.y - py) ^ 2 < 15 ^ 2 then ns.Path.Floor(f.height) end
    end
    f = f or {}
    f.cont, f.x, f.y, f.height = cont, px, py, ns.Path.Floor()
    db.floor = f
end

--- Says whether the cave floor goes up or down from here, and how far above or below you the end of the way is.
-- Args:
--   kind: the kind of way, from Path.Toward.
-- Returns:
--   the words, starting with a comma; "" outside caves.
function ns.RiseWords(kind)
    local ahead, whole
    if kind == "inside" or kind == "out" then ahead, whole = ns.Path.Rise() end
    if not ahead then return "" end
    local words = ahead <= -2 and ", go down" or ahead >= 2 and ", go up" or ", level here"
    if math.abs(whole) < 4 then return words end
    return ("%s: it's %d yd %s you"):format(words, math.floor(math.abs(whole) + 0.5), whole < 0 and "below" or "above")
end

--- Which way to go to a step: round steep ground where Path.lua knows a way on foot, else straight at it.
-- Args:
--   step: the step; yards, dN, dW: what Yards gave for it.
-- Returns:
--   the bearing from north, anticlockwise; the words for the yards line; and the yards on foot, where it knows them.
local function Heading(step, yards, dN, dW)
    local cont, px, py = PlayerWorld()
    if ns.Path and cont then
        ns.KeepFloor(cont, px, py)
        local x, y, rest, kind, whole = ns.Path.Toward(cont, px, py, px + dN, py + dW, step and step.above)
        if x then
            ns.trailAt = GetTime()
            local round = kind == "there" and rest > 1.4 * yards and rest > yards + 60
            return math.atan2(y - py, x - px), ("%d yd%s"):format(rest, round and " on foot, round the steep ground" or kind == "cave" and " to the cave mouth"
                or kind == "inside" and " inside" or kind == "out" and " to the way out"
                or kind == "link" and " to the portal" or kind == "near" and ", as near as you can walk" or " on foot")
                .. ns.RiseWords(kind),
                whole
        end
    end
    return math.atan2(dW, dN), ("%d yd"):format(yards)
end

-- The way on foot, as dots on the map and the minimap (2 Jan 2027: the arrow pointed past the pin, round a mountain, and
-- nothing showed why, so Luke went round the other side: "really hard").
ns.trail = { big = {}, small = {}, maps = {} }
local VIEW = { [true] = { 150, 120, 90, 60, 40, 25 }, [false] = { 233, 200, 167, 133, 100, 67 } }  -- minimap yards by zoom

local RAMP = { { 1, 0.95, 0.35 }, { 1, 0.62, 0.15 }, { 0.93, 0.32, 0.45 }, { 0.62, 0.36, 0.9 } }

--- Colours a dot by how far along the way it is, and makes the first ones bigger (2 Jan 2027, where the way out of a mine
-- passed itself: "work with the colour so it's obvious which are first").
-- Args:
--   d: the dot, `other` when it's on another floor: half the size and faint; n: its place in the way; count: how many are
--   drawn; size: how wide the first is.
function ns.trail.Shade(d, n, count, size)
    local f = count > 1 and (n - 1) / (count - 1) or 0
    local i = math.min(#RAMP - 1, 1 + math.floor(f * (#RAMP - 1)))
    local t, a, b = f * (#RAMP - 1) - (i - 1), RAMP[i], RAMP[i + 1]
    d[2]:SetVertexColor(a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t, a[3] + (b[3] - a[3]) * t, 1)
    size = size * (1 - 0.4 * f) * (d.other and 0.5 or 1)
    d:SetAlpha(d.other and 0.45 or 1)
    d:SetSize(size, size)
    for k = 1, 2 do d[k]:SetSize(size * d[k].part, size * d[k].part) end
    d:SetFrameLevel((d:GetParent():GetFrameLevel() or 1) + 1 + count - n)   -- where the way crosses itself, the sooner is on top
end

--- One dot of a trail, made when first needed, on a dark ring so it shows on snow and on woods.
-- Args:
--   dots: the list it belongs to; n: which; layer: the frame to draw on.
-- Returns:
--   the dot, a frame.
function ns.trail.Dot(dots, n, layer)
    local d = dots[n]
    if not d then
        d = CreateFrame("Frame", nil, layer)
        for i, c in ipairs({ { 0, 0, 0, 0.85, 1 }, { 1, 0.85, 0.2, 1, 0.62 } }) do
            local t = d:CreateTexture(nil, i == 1 and "ARTWORK" or "OVERLAY")
            t:SetTexture("Interface\\CHARACTERFRAME\\TempPortraitAlphaMask")  -- the game's plain white disc
            t:SetVertexColor(c[1], c[2], c[3], c[4])
            t:SetPoint("CENTER")
            d[i], t.part = t, c[5]
        end
        dots[n] = d
    end
    return d
end

--- Where a world place falls on a map, from the map's own corners.
-- Args:
--   map: the ui map id; cont: the continent the place is on; x, y: the place in world yards.
-- Returns:
--   its place across and down, 0 to 1; or nothing when it's another continent or off the map.
function ns.trail.OnMap(map, cont, x, y)
    local m = ns.trail.maps[map]
    if not m then
        local c, n, w = World(map, 0, 0)
        local _, s, e = World(map, 1, 1)
        m = { c = c, n = n, w = w, s = s, e = e }
        if c and s and n ~= s and w ~= e then ns.trail.maps[map] = m end
    end
    if m.c ~= cont or not m.s or m.n == m.s or m.w == m.e then return end
    local across, down = (y - m.w) / (m.e - m.w), (x - m.n) / (m.s - m.n)
    if across >= 0 and across <= 1 and down >= 0 and down <= 1 then return across, down end
end

--- Whether a place on the way is on another floor than you (2 Jan 2027: a ramp turned back under itself in Ban'ethil, and
-- the two floors' dots made a knot).
-- Args:
--   p: the place, from Path.Trail; n: its place in the way. The first two always count as your floor.
-- Returns:
--   true or false.
function ns.trail.OtherFloor(p, n)
    local here = ns.Path.Floor and ns.Path.Floor()
    return n > 2 and here and p[3] and math.abs(p[3] - here) > 6 or false
end

--- Draws the way in hand on the minimap, and on the big map while it's open. Called every tick.
function ns.trail.Draw()
    local T = ns.trail
    local cont, px, py = PlayerWorld()
    local way = cont and ns.Path and ns.trailAt == GetTime() and ns.Path.Trail(60, 12) or {}
    local used = 0
    if Minimap and Minimap.GetZoom then
        T.near = T.near or CreateFrame("Frame", nil, Minimap)
        T.near:SetFrameLevel((Minimap:GetFrameLevel() or 1) + 2)
        local inside = IsIndoors and IsIndoors() and true or false
        local yards = C_Minimap and C_Minimap.GetViewRadius and Call(C_Minimap.GetViewRadius)
        if not yards or Secret(yards) or yards <= 0 then yards = VIEW[inside][(Minimap:GetZoom() or 0) + 1] or 233 end
        local pixels = (Minimap:GetWidth() or 140) / 2 / yards
        local turn = GetCVar and GetCVar("rotateMinimap") == "1" and GetPlayerFacing() or 0
        local cos, sin = math.cos(turn), math.sin(turn)
        for n, p in ipairs(way) do
            local up, right = p[1] - px, py - p[2]
            if up * up + right * right < (0.93 * yards) ^ 2 then
                used = used + 1
                local d = T.Dot(T.small, used, T.near)
                d.other = T.OtherFloor(p, n)
                d:ClearAllPoints()
                d:SetPoint("CENTER", Minimap, "CENTER", (right * cos + up * sin) * pixels, (up * cos - right * sin) * pixels)
                d:Show()
            end
        end
    end
    for i = 1, used do T.Shade(T.small[i], i, used, 8) end
    for i = used + 1, #T.small do T.small[i]:Hide() end
    used = 0
    if WorldMapFrame and WorldMapFrame.GetCanvas and WorldMapFrame:IsShown() then
        local canvas, map = WorldMapFrame:GetCanvas(), WorldMapFrame:GetMapID()
        T.far = T.far or CreateFrame("Frame", nil, canvas)
        local levels = WorldMapFrame.GetPinFrameLevelsManager and WorldMapFrame:GetPinFrameLevelsManager()
        T.far:SetFrameLevel(levels and levels:GetValidFrameLevel("PIN_FRAME_LEVEL_FLIGHT_POINT") or 2020)
        local w, h = canvas:GetSize()
        local size = 11 / math.max(0.01, WorldMapFrame:GetCanvasScale())
        for n, p in ipairs(map and way or {}) do
            local across, down = T.OnMap(map, cont, p[1], p[2])
            if across then
                used = used + 1
                local d = T.Dot(T.big, used, T.far)
                d.other = T.OtherFloor(p, n)
                d:ClearAllPoints()
                d:SetPoint("CENTER", canvas, "TOPLEFT", across * w, -down * h)
                d:Show()
            end
        end
        for i = 1, used do T.Shade(T.big[i], i, used, size) end
    end
    for i = used + 1, #T.big do T.big[i]:Hide() end
end

--- Takes the trail off both maps.
function ns.trail.Clear()
    for _, dots in ipairs({ ns.trail.small, ns.trail.big }) do
        for _, d in ipairs(dots) do d:Hide() end
    end
end

local function MapName(mapID)
    local info = C_Map.GetMapInfo(mapID)
    return info and info.name or ("map " .. mapID)
end

-- Blizzard's map pin on the step, so the game draws its own marker in the world. Within PIN_NEAR yards it comes
-- down, because there it only covers what stands at the spot, such as a quest giver's "?" or "!" (14 Dec, Luke:
-- "remove it when it blocks quest '?' symbol"); Wayfinder's arrow still points. It goes back up past PIN_FAR.
local PIN_NEAR, PIN_FAR = 40, 60
local pinNear  -- the step whose pin is down because you're close to it
local function Pin(step)
    local key = step and step.x and ("%d:%.2f:%.2f"):format(step.map, step.x, step.y)
    local yards = key and Yards(step)
    if yards and yards <= PIN_NEAR then pinNear = key
    elseif pinNear and (pinNear ~= key or (yards and yards > PIN_FAR)) then pinNear = nil end
    if key and key == pinNear then
        if pinned ~= "near" then
            pinned = "near"
            if C_Map.ClearUserWaypoint then
                if C_SuperTrack then C_SuperTrack.SetSuperTrackedUserWaypoint(false) end
                C_Map.ClearUserWaypoint()
            end
        end
        return
    end
    if key == pinned then return end
    pinned = key
    if not key or not (C_Map.SetUserWaypoint and UiMapPoint) then return end
    if C_Map.CanSetUserWaypointOnMap and not C_Map.CanSetUserWaypointOnMap(step.map) then return end
    C_SuperTrack.SetSuperTrackedUserWaypoint(false)
    C_Map.ClearUserWaypoint()
    C_Map.SetUserWaypoint(UiMapPoint.CreateFromCoordinates(step.map, step.x / 100, step.y / 100))
    C_SuperTrack.SetSuperTrackedUserWaypoint(true)
end

-- The pin's hover says which stop it marks (23 Dec, Luke: "could the map pin mouse over actually show what it's
-- pinning?"); the game's own says only "Map Pin" and how to share it. A pin you placed yourself is left alone.

--- The stop the map pin marks, if the pin is Wayfinder's.
-- Returns:
--   step, its number, the count, the run; or nothing.
function ns.PinnedStep()
    local step, n, total, run = Current()
    if not (step and step.x and pinned == ("%d:%.2f:%.2f"):format(step.map, step.x, step.y)) then return end
    local at = Call(C_Map.GetUserWaypoint)
    local p = at and at.position
    if not p or at.uiMapID ~= step.map or math.abs(p.x * 100 - step.x) > 0.1 or math.abs(p.y * 100 - step.y) > 0.1 then
        return
    end
    return step, n, total, run
end

if hooksecurefunc and WaypointLocationPinMixin and WaypointLocationPinMixin.OnMouseEnter then
    hooksecurefunc(WaypointLocationPinMixin, "OnMouseEnter", function()   -- the big map
        local step, n, total, run = ns.PinnedStep()
        if not step then return end
        local first = _G.GameTooltipTextLeft1
        if first then first:SetText(step.title) end                      -- the game's sharing tips stay below
        GameTooltip:AddLine(" ")
        if step.note then GameTooltip:AddLine(step.note, 1, 1, 1, true) end
        GameTooltip:AddLine(("Wayfinder: %s, stop %d of %d"):format(run.name, n, total), 0.83, 0.63, 0.09)
        GameTooltip:Show()
    end)
end
if TooltipDataProcessor and Enum and Enum.TooltipDataType and Enum.TooltipDataType.MinimapMouseover then
    TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.MinimapMouseover, function(tip)
        local step = tip == GameTooltip and ns.PinnedStep()
        if not step then return end
        for i = 1, tip:NumLines() do                                     -- one line for each thing under the mouse
            local line = _G["GameTooltipTextLeft" .. i]
            local text = line and line:GetText()
            if text and not Secret(text) and (text == MAP_PIN_SHARING or text == "Map Pin") then
                line:SetText(step.title)
                tip:Show()                                               -- refits the box to the longer name
                return
            end
        end
    end)
end

local function CharKey() return UnitName("player") .. "-" .. GetRealmName() end

-- "Wayfinder · Zulcalice", the name in your class colour, and "(any character)" for a run nobody owns
local function WhoTag(run)
    local class = select(2, UnitClass("player"))
    local cc = RAID_CLASS_COLORS and RAID_CLASS_COLORS[class]
    local name = UnitName("player")
    local tag = ("|cffd4a017Wayfinder|r · %s"):format(cc and cc.colorStr and ("|c%s%s|r"):format(cc.colorStr, name) or name)
    if run and not run.char and not run.live and run.id ~= "catch-up" and run.id ~= "my-waypoints" then
        tag = tag .. " |cff999999(any character)|r"
    end
    return tag
end

-- Save the names in this character's minimap tracking menu, to read from the saved variables. Guessing a "Lumber"
-- entry there wrongly flagged a character who can chop (players report the Harvesting Hatchet item toggles lumber
-- display instead), so this is a record only, not a check.
local function RecordTracking()
    if not (C_Minimap and C_Minimap.GetNumTrackingTypes) then return end
    local names = {}
    for i = 1, C_Minimap.GetNumTrackingTypes() or 0 do
        local t = C_Minimap.GetTrackingInfo(i)
        if t and t.name then names[#names + 1] = t.name end
    end
    db.chars[CharKey()] = { tracking = names, at = time() }
end

-- Live modes ------------------------------------------------------------------------------------------------
-- Quest mode: every quest in your log with a place on this continent, from the quest map pins
-- (C_QuestLog.GetQuestsOnMap on each zone of the continent) and, for the rest, the quest's next waypoint
-- (C_QuestLog.GetNextWaypoint). Gather mode: the herb and ore spots of the gather runs in Route.lua that lie in your
-- zone, kept to the gathering professions this character has when that can be read. Either way the stops are
-- put in world yards and ordered as the shortest open tour from you (Tour.lua). Quest mode works it out again
-- when the quest log changes or you reach a stop; Gather mode when you change zone or skills, and otherwise moves
-- on as the gather runs do. Rebuilds wait REBUILD_GAP seconds after the last.

local REBUILD_GAP, QUEST_YARDS = 2, 20
-- the arrow and wisp take the next node's colour in Gather mode: leaf green for a herb, copper for ore
local KIND_COLOUR = { herb = { 0.45, 0.85, 0.35 }, ore = { 0.85, 0.5, 0.25 } }
local GATHER_SKILL = { [182] = "herb", [186] = "ore" }  -- SkillLineIDs: Herbalism, Mining (warcraft.wiki.gg)
local ORE_NAMES = { "vein", "deposit", "amber", "%f[%a]ore%f[%A]", "lode", "seam", "chunk" }
local MAP_ZONE, MAP_CONTINENT = 3, 2  -- Enum.UIMapType
local dirty, builtAt, reached = true, -math.huge, {}

--- Herb or ore, for a gather run's step: the step's own kind or name first, then the run's.
-- Args:
--   step: a run step; its title reads "<node>, <zone>".
--   run: the run it belongs to.
-- Returns:
--   "herb", "ore", or nil for a step that isn't a node (such as "Auberdine: the mailbox").
local function NodeKind(step, run)
    if step.kind == "herb" or step.kind == "ore" then return step.kind end
    local name = (step.title or ""):match("^([^,]*)") or ""
    if name == "" or name:find(":") then return nil end
    local lower = name:lower()
    for _, pattern in ipairs(ORE_NAMES) do
        if lower:find(pattern) then return "ore" end
    end
    if (run.name or ""):match("^Mine:") then return "ore" end
    return "herb"
end

--- The map of a given type that holds a map, climbing its parents.
-- Args:
--   mapID: a uiMapID.
--   mapType: the Enum.UIMapType wanted (zone or continent).
-- Returns:
--   That map's ID, or nil if none is found.
local function MapOfType(mapID, mapType)
    for _ = 1, 10 do
        local info = mapID and C_Map.GetMapInfo and Call(C_Map.GetMapInfo, mapID)
        if not info or Secret(info.mapType) then return end
        if info.mapType == mapType then return mapID end
        mapID = info.parentMapID
    end
end

--- The gathering professions this character has, where the game says.
-- Returns:
--   A table such as { herb = true }, or nil when neither shows (unknown, so nothing is filtered out).
local function Gathers()
    if not C_SkillInfo then return end
    local has = {}
    for id, kind in pairs(GATHER_SKILL) do
        local info = Call(C_SkillInfo.GetSkillLineInfoByID, id)
        if info and not Secret(info.rank) and (info.rank or 0) > 0 then has[kind] = true end
    end
    local n = Call(C_SkillInfo.GetNumSkillLines)
    for i = 1, (n and not Secret(n)) and n or 0 do
        local info = Call(C_SkillInfo.GetSkillLineInfo, i)
        local kind = info and not Secret(info.skillID) and GATHER_SKILL[info.skillID]
        if kind then has[kind] = true end
    end
    if next(has) then return has end
end

--- Order stops as the shortest open tour from you and make them the live run's steps.
-- Args:
--   run: the live run.
--   start: your world position, { x, y }.
--   stops: an array of { x, y, step } in world yards.
local function SetTour(run, start, stops)
    local steps = {}
    for i, s in ipairs(ns.Tour.Tour(start, stops)) do steps[i] = s.step end
    run.steps, run.built = steps, true
    db.at[run.id] = steps[1] and steps[1].id
    lastSpot = nil
end

local GATHER_NEAR = 60  -- Gather mode tours this many of the zone's spots, the nearest to you

--- Gather mode: the herb and ore spots known in your zone.
-- Args:
--   run: the live gather run.
-- Returns:
--   True once built; false while your position can't be read.
local function BuildGather(run)
    local pc, px, py = PlayerWorld()
    if not pc then return false end
    local zone = MapOfType(C_Map.GetBestMapForUnit("player"), MAP_ZONE) or C_Map.GetBestMapForUnit("player")
    local has, faction, zoneOf, seenKey, stops = Gathers(), UnitFactionGroup("player"), {}, {}, {}
    for _, r in ipairs(ns.RUNS or {}) do
        if r.mode == "gather" and not r.item and not (r.name or ""):match("^Lumber") then
            for _, s in ipairs(r.steps or {}) do
                local kind = s.x and s.map and (not s.faction or s.faction == faction) and NodeKind(s, r)
                if kind and (not has or has[kind]) then
                    if zoneOf[s.map] == nil then zoneOf[s.map] = MapOfType(s.map, MAP_ZONE) or s.map end
                    -- the zone first: world positions only for this zone's spots (there are thousands in all)
                    local key = zoneOf[s.map] == zone and ("%d:%.1f:%.1f"):format(s.map, s.x, s.y)
                    if key and not seenKey[key] then
                        seenKey[key] = true
                        local c, wx, wy = World(s.map, s.x / 100, s.y / 100)
                        if c == pc then
                            stops[#stops + 1] = { x = wx, y = wy, step = { id = "g-" .. key, map = s.map, x = s.x,
                                y = s.y, title = s.title, kind = kind } }
                        end
                    end
                end
            end
        end
    end
    -- the GATHER_NEAR spots nearest you: a zone holds hundreds, and the tour is worked out in one frame
    if #stops > GATHER_NEAR then
        for _, st in ipairs(stops) do st.d = (st.x - px) ^ 2 + (st.y - py) ^ 2 end
        table.sort(stops, function(a, b) return a.d < b.d end)
        for i = #stops, GATHER_NEAR + 1, -1 do stops[i] = nil end
    end
    run.zone, run.filter = zone and MapName(zone), has
    SetTour(run, { x = px, y = py }, stops)
    return true
end

--- The zone maps of the continent you're on, and the map you're on.
-- Returns:
--   An array of uiMapIDs.
local function ContinentZones()
    local here = C_Map.GetBestMapForUnit("player")
    local out, seenMap = {}, {}
    local function Add(m) if m and not seenMap[m] then seenMap[m] = true; out[#out + 1] = m end end
    Add(here)
    Add(MapOfType(here, MAP_ZONE))
    local cont = MapOfType(here, MAP_CONTINENT)
    local kids = cont and C_Map.GetMapChildrenInfo and Call(C_Map.GetMapChildrenInfo, cont, MAP_ZONE, true)
    for _, k in ipairs(type(kids) == "table" and kids or {}) do
        if not Secret(k.mapID) then Add(k.mapID) end
    end
    return out
end

--- Quest mode: your quests' objectives on this continent, less the ones you've just reached.
-- Args:
--   run: the live quest run.
-- Returns:
--   True once built; false while your position can't be read.
local function BuildQuests(run)
    local pc, px, py = PlayerWorld()
    if not pc then return false end
    local Q = C_QuestLog
    local titles, ids = {}, {}
    local n = Q and Call(Q.GetNumQuestLogEntries)
    for i = 1, (n and not Secret(n)) and n or 0 do
        local info = Call(Q.GetInfo, i)
        local id = info and info.questID
        if id and not Secret(id) and not Secret(info.isHeader) and not info.isHeader and not info.isHidden then
            titles[id] = (not Secret(info.title) and info.title) or ("Quest " .. id)
            ids[#ids + 1] = id
        end
    end
    table.sort(ids)
    local where = {}
    if #ids > 0 then
        for _, m in ipairs(ContinentZones()) do
            local pois = Call(Q.GetQuestsOnMap, m)
            for _, p in ipairs(type(pois) == "table" and pois or {}) do
                local id = p.questID
                if id and not Secret(id) and titles[id] and not where[id] and not p.isQuestStart
                    and not Secret(p.x) and not Secret(p.y) and p.x and p.y then
                    where[id] = { map = m, x = p.x, y = p.y }
                end
            end
        end
    end
    local stops = {}
    for _, id in ipairs(ids) do
        local w = where[id]
        if not w then
            local m, x, y = Call(Q.GetNextWaypoint, id)
            if m and x and y and not (Secret(m) or Secret(x) or Secret(y)) then w = { map = m, x = x, y = y } end
        end
        local c, wx, wy
        if w then c, wx, wy = World(w.map, w.x, w.y) end
        if c and c == pc then
            local key = ("%d:%.1f:%.1f"):format(w.map, w.x * 100, w.y * 100)
            if reached[id] ~= key then
                local done = Call(Q.ReadyForTurnIn, id)
                if done == nil or Secret(done) then done = Call(Q.IsComplete, id) end
                done = done == true
                stops[#stops + 1] = { x = wx, y = wy, step = { id = "q" .. id, quest = id, key = key, map = w.map,
                    x = w.x * 100, y = w.y * 100, title = (done and "Turn in: " or "") .. titles[id] } }
            end
        end
    end
    SetTour(run, { x = px, y = py }, stops)
    return true
end

--- Work the live run out again from where you stand, if a mode is on.
local function Rebuild()
    local run = db.mode and LIVE[db.mode]
    if not run then return end
    if (run.live == "quest" and BuildQuests or BuildGather)(run) then dirty, builtAt = false, GetTime() end
end

--- Each tick: rebuild a live run that's out of date, no sooner than REBUILD_GAP after the last.
local function LiveTick()
    if db.mode and dirty and GetTime() - builtAt >= REBUILD_GAP then Rebuild() end
end

--- A quest stop reached (or skipped with Next): leave it out until its place changes, and rebuild.
-- Args:
--   step: the live quest step.
local function ReachQuest(step)
    if step and step.quest then reached[step.quest] = step.key end
    dirty = true
end

-- the mode toggle goes round these four: two live modes, then today's two runs (tools/today.py writes them)
local MODE_ORDER = { "quest", "gather", "fun", "vendor" }
local MODE_LABEL = { quest = "Quest", gather = "Gather", fun = "Fun", vendor = "Vendor" }
local TODAY_RUN = { fun = "today-fun", vendor = "today-vendor" }

--- Whether a run with this id is offered to this character now.
-- Args:
--   id: the run id.
-- Returns:
--   true if it is.
local function HasRun(id)
    for _, r in ipairs(Runs()) do if r.id == id then return true end end
    return false
end

--- The toggle's mode now: a live mode, "fun" or "vendor" while you follow that today run, or nil.
local function CurrentMode()
    if db.mode then return db.mode end
    for mode, id in pairs(TODAY_RUN) do if db.active == id then return mode end end
end

--- The mode button's label: the mode you're in, or "Modes" while you follow another run.
local function ModeLabel()
    if not modeButton then return end
    modeButton:SetText(MODE_LABEL[CurrentMode()] or "Modes")
end

--- Switch mode for this character, saved per character.
-- Args:
--   mode: "quest", "gather", "fun", "vendor", or nil for the runs.
--   quiet: true to switch without a word in chat.
local function SetMode(mode, quiet)
    if TODAY_RUN[mode] then
        if not HasRun(TODAY_RUN[mode]) then
            return Print(("No %s run yet: it's written while the game is closed, after you log out."):format(
                MODE_LABEL[mode]:lower()))
        end
        db.active = TODAY_RUN[mode]
    end
    db.mode = LIVE[mode] and mode or nil
    db.modeBy[CharKey()] = db.mode
    ModeLabel()
    reached, dirty, builtAt = {}, true, -math.huge
    if LIVE[mode] then LIVE[mode].steps, LIVE[mode].built = {}, false end  -- never show an old route
    Rebuild()
    if quiet then return end
    if db.mode == "quest" then
        Print("Quest mode: the shortest walk through your quests from where you stand, by distance, not quest order.")
    elseif db.mode == "gather" then
        Print("Gather mode: the herb and ore spots near you, nearest first. Green is a herb, copper is ore.")
    elseif mode == "fun" then
        Print("Fun run: today's quests picked for fun, in the order to do them.")
    elseif mode == "vendor" then
        Print("Vendor run: buy from the Darnassus vendors, then post at the auction house.")
    else
        Print("Back to your runs.")
    end
    Announce()
end

--- /wf mode [quest|gather|fun|vendor|off]: go round Quest, Gather, Fun and Vendor (skipping a today run not
--- written yet), or choose one, or go back to the runs.
-- Args:
--   arg: the word after /wf mode, lower case.
local function ModeCommand(arg)
    if MODE_LABEL[arg] then return SetMode(arg) end
    if arg == "off" or arg == "runs" then return SetMode(nil) end
    local now = CurrentMode()
    local at = 0
    for i, m in ipairs(MODE_ORDER) do if m == now then at = i end end
    for k = 1, #MODE_ORDER do
        local m = MODE_ORDER[(at + k - 1) % #MODE_ORDER + 1]
        if not TODAY_RUN[m] or HasRun(TODAY_RUN[m]) then return SetMode(m) end
    end
end

-- Display ---------------------------------------------------------------------------------------------------

-- show the arrow frame nearest a counter-clockwise bearing (0 = straight ahead), or hide it
local Wisp, Boned  -- defined below

--- Point the arrow, the wisp or the bone the way to go, or hide it when there is no way to point.
-- Args:
--   bearing: radians, anticlockwise from straight ahead; nil for no direction.
local function Point(bearing)
    if Boned() then
        arrow:Hide(); shadow:Hide()
        if bone.SetRotation then bone:SetRotation(bearing or 0) end
        bone.pointing = bearing ~= nil
        bone:Show()
        return
    end
    if bone then bone:Hide() end
    if bearing then
        local i = math.floor((bearing % (2 * math.pi)) / (2 * math.pi) * FRAMES + 0.5) % FRAMES
        local l, t = (i % COLS) / COLS, math.floor(i / COLS) / COLS
        arrow:SetTexCoord(l, l + 1 / COLS, t, t + 1 / COLS)
        shadow:SetTexCoord(l, l + 1 / COLS, t, t + 1 / COLS)
        arrow:Show(); shadow:Show()
        arrow.idle = nil
        if not Wisp() then arrow:SetAlpha(1) end
    elseif db and db.fold == 2 then
        -- folded all the way down, the guide is all there is: with nowhere to point it stays, faint and facing
        -- ahead, so there is still something to click open (12 Dec, Luke: "click the wayfinder twice and it
        -- disappeared")
        arrow:SetTexCoord(0, 1 / COLS, 0, 1 / COLS)
        shadow:SetTexCoord(0, 1 / COLS, 0, 1 / COLS)
        arrow:Show(); shadow:Hide()
        arrow.idle = true
        if not Wisp() then arrow:SetAlpha(0.45) end
    else
        arrow:Hide(); shadow:Hide()
        arrow.idle = nil
    end
end

-- the wisp is the default for night elves; WayfinderDB.wisp (set by /wf wisp) overrides it either way
function Wisp()
    if db and db.wisp ~= nil then return db.wisp end
    return select(2, UnitRace("player")) == "NightElf"
end

-- Race picks the guide at every fold level (12 Dec, Luke: "CLASS AND RACE... wisp for nelfs"): the wisp for a
-- night elf, the arrow for everyone else. /wf wisp still swaps the wisp in or out.
-- An orc's own guide is off: the hand-drawn bone and tusk didn't read (Luke, 12 Dec: "just remove the cartoon dick
-- and tusk"), so an orc follows the arrow until there's art worth showing.
function Boned()
    return false
end

-- Class tints the guide now and then: a faint drift towards the class's colour that comes and goes on a slow
-- wave, there about one moment in seven and gone the rest ("druid has slightly green tint sometimes"). A druid's
-- drifts green, the colour of the wild, not the orange of the class colour; every other class drifts to its own.
local DRIFT_PERIOD, DRIFT_MAX, DRIFT_FROM = 45, 0.35, 0.8
local DRIFT_COLOUR = { DRUID = { 0.45, 1, 0.5 } }

--- How far the guide leans to its class colour now: 0 most of the time, up to DRIFT_MAX at the wave's crest.
-- Returns:
--   The weight (0 to DRIFT_MAX) and the class colour as { r, g, b }, or 0 and nil when the class has none.
local function Drift()
    local class = select(2, UnitClass("player"))
    local c = DRIFT_COLOUR[class]
    local cc = not c and RAID_CLASS_COLORS and RAID_CLASS_COLORS[class]
    c = c or (cc and { cc.r, cc.g, cc.b })
    if not c then return 0, nil end
    local s = math.sin(GetTime() * 2 * math.pi / DRIFT_PERIOD)
    return math.max(0, (s - DRIFT_FROM) / (1 - DRIFT_FROM)) * DRIFT_MAX, c
end

--- Lean a white guide (the wisp or the bone) towards the class colour by the drift's weight.
-- Args:
--   tex: the texture to colour.
local WISP_TEAL = { 0.45, 1, 0.85 }  -- the wisp's own blue-green (Luke, 19 Dec 2026), not the class colour

local function Drifted(tex)
    if tex == arrow and Wisp() then tex:SetVertexColor(WISP_TEAL[1], WISP_TEAL[2], WISP_TEAL[3], 1) return end
    local w, c = Drift()
    if not c then tex:SetVertexColor(1, 1, 1, 1) return end
    tex:SetVertexColor(1 + (c[1] - 1) * w, 1 + (c[2] - 1) * w, 1 + (c[3] - 1) * w, 1)
end

local tinted  -- the Gather mode colour on the arrow now, or nil for its own

-- the arrow or the wisp, as chosen; called once the frame exists and whenever /wf wisp switches
local function ApplyLook()
    if not arrow then return end
    tinted = nil
    local class = select(2, UnitClass("player"))
    local cc = RAID_CLASS_COLORS and RAID_CLASS_COLORS[class]
    if Wisp() then
        arrow:SetTexture(WISP); arrow:SetBlendMode("ADD")
        arrow:SetVertexColor(WISP_TEAL[1], WISP_TEAL[2], WISP_TEAL[3], 1)
        for _, m in ipairs(motes) do m:SetVertexColor(WISP_TEAL[1], WISP_TEAL[2], WISP_TEAL[3], 1) end
        shadow:SetTexture(WISP); shadow:SetBlendMode("BLEND"); shadow:SetVertexColor(0, 0, 0, 0.35)
        shadow:SetSize(SIZE * 1.1, SIZE * 1.1)
    else
        arrow:SetTexture(ARROW); arrow:SetBlendMode("BLEND")
        if cc then arrow:SetVertexColor(cc.r, cc.g, cc.b, 1) else arrow:SetVertexColor(1, 0.82, 0.2, 1) end
        shadow:SetTexture(EDGE); shadow:SetBlendMode("BLEND"); shadow:SetVertexColor(0, 0, 0, 1)
        shadow:SetSize(SIZE, SIZE)
        arrow:SetSize(SIZE, SIZE)
        for _, m in ipairs(motes) do m:Hide() end
    end
end

--- Colour the arrow or wisp for Gather mode's next node, or give it back its own look.
-- Args:
--   colour: { r, g, b } from KIND_COLOUR, or nil.
local function Tint(colour)
    if colour == tinted then return end
    if colour then
        arrow:SetVertexColor(colour[1], colour[2], colour[3], 1)
        if bone then bone:SetVertexColor(colour[1], colour[2], colour[3], 1) end  -- an orc's bone too
        tinted = colour
    else
        ApplyLook()
    end
end

-- the wisp breathes (alpha and size on slow sines) and its motes circle it on a tilted ellipse, as if on the
-- ground around it, each brightening and dimming on its own phase
local function Animate()
    if Boned() then  -- the bone glows slowly while it points, and dims when there's nowhere to point
        bone:SetAlpha(bone.pointing and (0.8 + 0.2 * math.sin(GetTime() * 2.2)) or 0.45)
        if not tinted then Drifted(bone) end
    elseif Wisp() and arrow and not tinted then
        Drifted(arrow)   -- Gather mode's herb and ore colours win over the class drift
    end
    if not (Wisp() and arrow and arrow:IsShown()) then
        for _, m in ipairs(motes) do m:Hide() end
        return
    end
    local t = GetTime()
    arrow:SetAlpha(0.8 + 0.2 * math.sin(t * 2.2))
    local grow = 1 + 0.035 * math.sin(t * 1.7)
    arrow:SetSize(SIZE * grow, SIZE * grow)
    for i, m in ipairs(motes) do
        local a = t * (0.7 + 0.15 * i) + i * math.pi / 2
        local r = 26 + 5 * math.sin(t * 1.3 + i)
        m:ClearAllPoints()
        m:SetPoint("CENTER", arrow, "CENTER", math.cos(a) * r, math.sin(a) * r * 0.45 + 4)
        m:SetAlpha(0.35 + 0.45 * (0.5 + 0.5 * math.sin(t * 2.6 + i * 1.7)))
        m:Show()
    end
end

local Chrome  -- set with the frame, below: text and buttons up on hover, down at rest
local function Update()
    local over = frame:IsMouseOver()
    frame:SetAlpha(over and HOVER_ALPHA or (Wisp() and WISP_ALPHA or ALPHA))
    Chrome(over)
    ModeLabel()  -- a run picked from the menu or with the run name can be Fun or Vendor
    local step, n, total, run = Current()
    Tint(run and run.live == "gather" and step and KIND_COLOUR[step.kind] or nil)
    if not run then
        Point(); title:SetText("No runs loaded"); learn:SetText(""); info:SetText("")
        return
    end
    runButton:SetText(("%s  %d/%d"):format(run.name, math.min(n, total), total))
    who:SetText(WhoTag(run))
    Pin(step)
    if run.live and total == 0 then
        Point(); learn:SetText(""); info:SetText("/wf mode switches modes")
        if not run.built then
            title:SetText("Working out the route")
        elseif run.live == "quest" then
            title:SetText("No quests with a place on this continent")
        else
            title:SetText(("No herb or ore spots known in %s"):format(run.zone or "this zone"))
        end
        return
    end
    if not step then
        Point(); title:SetText("|cff33ff33Run complete|r"); learn:SetText("")
        info:SetText("Next starts it again"); nextButton:SetText("Restart")
        return
    end
    title:SetText(step.title .. ns.QuestWords(step))
    if run.mode == "gather" then
        -- a gather run: spawn points to sweep. Passing near this spot or any of the next few moves you on past
        -- it, and the end loops back to the start.
        local steps = Steps(run)
        for k = math.min(#steps, n + GATHER_AHEAD), n, -1 do
            local y = steps[k].id ~= lastSpot and Yards(steps[k])
            if y and y <= GATHER_YARDS then
                lastSpot = steps[k].id  -- still standing there next tick mustn't count it again
                SetAt(run, steps[k % #steps + 1])
                -- no lumber since the last spot: it was empty. Now and then, the peon says so.
                local have = Have(run)
                local t = trip[run.id] or { spots = 0, empty = 0 }
                trip[run.id] = t
                t.spots = t.spots + 1
                if have and have == spotHave[run.id] then
                    t.empty = t.empty + 1
                    if GetTime() - quipAt > 60 and math.random() < 0.25 then
                        quipAt = GetTime()
                        Laezel(EMPTY[math.random(#EMPTY)])
                    end
                end
                spotHave[run.id] = have
                return
            end
        end
        local have = Have(run)
        if have and run.need then
            local wood = run.name:gsub("^Lumber: ", "")
            local count = have >= run.need and ("|cff33ff33%s %d/%d, done!|r"):format(wood, have, run.need)
                or ("|cffffd100%s %d/%d|r"):format(wood, have, run.need)
            learn:SetText(("%s   spot %d/%d"):format(count, n, total))
            if seen[run.id] and have > seen[run.id] then
                Print(("+%d %s: %d/%d"):format(have - seen[run.id], wood, have, run.need))
                for _, m in ipairs(MILESTONE) do
                    if seen[run.id] < run.need * m[1] and have >= run.need * m[1] then Laezel(m[2]) end
                end
                if have >= run.need and seen[run.id] < run.need then
                    Voice("done")
                    -- the report card, then a haiku
                    local t = trip[run.id]
                    if t and t.spots > 0 then
                        local trees = t.spots - t.empty
                        Print(("Run report: %d spots visited. %d had a tree. %d were just trees. Efficiency %d%%.")
                            :format(t.spots, trees, t.empty, math.floor(100 * trees / t.spots + 0.5)))
                    end
                    Laezel("It is done. The forest will remember you. Not fondly.")
                    Print("The last log is cut. / The forest did not consent. / Work complete. Zug zug.")
                else
                    Voice("chop")
                end
            elseif seen[run.id] == nil then
                Voice("ready")  -- first look at this run since login or switching to it
            end
            seen[run.id] = have
        else
            learn:SetText(("Spot %d/%d%s"):format(n, total, run.need and (", need " .. run.need) or ""))
        end
        nextButton:SetText("Skip")
        local yards, dN, dW = Yards(step)
        if yards then
            local way, words = Heading(step, yards, dN, dW)
            Point(way - (GetPlayerFacing() or 0)); info:SetText(words)
        else
            Point(); info:SetText(("Travel to %s"):format(MapName(step.map)))
        end
        return
    end
    local passed, far = ns.ReadyBehind(run, step)
    learn:SetText(passed and ("|cff33ff33Passed, and ready to hand in:|r %s, %d yd. Back goes to it"):format(passed.title, far)
        or step.learn and ("|cff33ff33Learn:|r " .. step.learn) or (step.note or ""))
    nextButton:SetText("Next")
    if run.id == "catch-up" and db.parked then
        Point(); title:SetText("|cffffd100Parked for the queue|r"); info:SetText("It picks up here when you're back")
        return
    end
    if not step.x then
        Point()
        -- a quest step the game can't place: say whether the quest is even in the log (8 Dec: a dropped quest's
        -- stop said "drop a map pin at the trainer", and its body on the Thandol Span did nothing)
        local qid = tonumber((step.id or ""):match("^q(%d+)$"))
        local Q = C_QuestLog
        if qid and ns.HandedIn(qid) then
            info:SetText("|cff33ff33Handed in.|r Next moves on")
        elseif qid and Q and Q.GetLogIndexForQuestID and not Call(Q.GetLogIndexForQuestID, qid) then
            info:SetText("|cffff6060Not in your quest log:|r pick it up from its giver again, or Next to skip")
        elseif qid then
            info:SetText(step.hint or ("Go to %s: the arrow points once the quest shows on the map"):format(
                MapName(step.map)))
        else
            info:SetText(step.hint or ("Go to %s, then drop a map pin at the trainer"):format(MapName(step.map)))
        end
        return
    end
    local yards, dN, dW = Yards(step)
    local way, words, walk
    if yards then way, words, walk = Heading(step, yards, dN, dW) end
    local over = walk and walk > yards + 40  -- close on the map but not there: on a cave's roof, or the floor above
    if run.live == "quest" and yards and yards <= QUEST_YARDS and not over then ReachQuest(step) end  -- rebuilt next tick or so
    if not yards then
        Point(); info:SetText(PlayerWorld() and ("Travel to %s"):format(MapName(step.map)) or "No position here")
    elseif yards <= ARRIVE_YARDS and not over then
        Point(); info:SetText("|cff33ff33Arrived|r")
        nextButton:SetText("|cff33ff33Done|r")
    else
        Point(way - (GetPlayerFacing() or 0))
        info:SetText(words)
    end
end

function Announce()
    local step, n, total, run = Current()
    if not run then return end
    if step and run.mode == "gather" then
        local how = run.item and "Chop the trees with the yellow axe" or "Pick and mine what's there"
        Print(("%s: %d spots, from spot %d. %s; the arrow moves on as you pass.")
            :format(run.name, total, n, how))
    elseif step then
        Print(("%s %d/%d: %s%s%s"):format(run.name, n, total, step.title,
            step.learn and (" - learn " .. step.learn) or "", step.note and (". " .. step.note) or ""))
    else
        Print(run.name .. " complete")
    end
end

-- Actions ---------------------------------------------------------------------------------------------------

local function Next()
    local step, n, _, run = Current()
    if not run then return end
    if run.live == "quest" and step then  -- done with this stop: the walk is worked out again without it
        ReachQuest(step)
        Rebuild()
        return Announce()
    end
    local steps = Steps(run)
    if step then SetAt(run, steps[n + 1]) else SetAt(run, steps[1]) end
    -- a finished catch-up hands you back to the run it interrupted
    if run.id == "catch-up" and step and not steps[n + 1] and db.returnTo and db.returnTo ~= "catch-up" then
        db.active, db.returnTo = db.returnTo, nil
        local back = ActiveRun()
        Print(("Catch-up done. Back to %s."):format(back and back.name or "your run"))
    end
    Announce()
end

-- Quest stops tick themselves off (23 Dec: a report handed in read "Not in your quest log: pick it up again"). A stop
-- is over once its quest is handed in; one marked `collect` is over once the quest's objectives are done. `turnin` names
-- the quest for a stop whose own id isn't one. Each stop moves on by itself once a session, so Back still works.
ns.handedIn, ns.movedOn = {}, {}

--- Whether a quest has been handed in, by this session's hand-ins or the game's own record.
-- Args:
--   id: the quest id.
-- Returns:
--   true or false.
function ns.HandedIn(id)
    local Q = C_QuestLog
    return ns.handedIn[id] or (Q and Q.IsQuestFlaggedCompleted and Call(Q.IsQuestFlaggedCompleted, id) == true) or false
end

--- Whether every quest a stop gives you is in your log, or already handed in.
-- Args:
--   step: the stop; `takes` is one quest id or a list of them.
-- Returns:
--   true or false; true for a stop that gives none.
function ns.QuestsTaken(step)
    local Q = C_QuestLog
    for _, id in ipairs(type(step.takes) == "table" and step.takes or { step.takes }) do
        local held = Q and Q.GetLogIndexForQuestID and Call(Q.GetLogIndexForQuestID, id)
        if not held and not ns.HandedIn(id) then return false end
    end
    return true
end

--- The nearest stop already passed in a run whose quest is ready to hand in, close by (2 Jan 2027: two were waiting in
-- Dolanaar while the guide led to a portal 1,754 yards off).
-- Args:
--   run: the run; step: the stop in hand.
-- Returns:
--   the stop and the yards to it, or nil when there's none within 400 yards.
function ns.ReadyBehind(run, step)
    local Q, best, near = C_QuestLog, nil, 400
    if run.live or not (Q and Q.IsComplete and Q.GetLogIndexForQuestID) then return end
    for _, s in ipairs(Steps(run)) do
        if s.id == step.id then break end
        local id = s.turnin
        if id and id ~= step.turnin and not s.collect and not ns.HandedIn(id) and Call(Q.GetLogIndexForQuestID, id)
            and Call(Q.IsComplete, id) == true then
            local yards = Yards(s)
            if yards and yards < near then best, near = s, yards end
        end
    end
    return best, best and near
end

--- Moves the current run past every stop in a row whose quests are handed in, done or picked up, as the stop asks.
function ns.QuestCheck()
    local moved, Q = false, C_QuestLog
    for _ = 1, 30 do
        local step, n, _, run = Current()
        if not step or run.live then break end
        local id = step.turnin or tonumber((step.id or ""):match("^q(%d+)$"))
        local key = run.id .. "/" .. tostring(step.id)
        if not (id or step.takes) or ns.movedOn[key] then break end
        local done = step.takes and not step.turnin or ns.HandedIn(id)
            or (step.collect and Q and Q.IsComplete and Call(Q.IsComplete, id) == true)
        if not (done and ns.QuestsTaken(step)) then break end
        ns.movedOn[key], moved = true, true
        SetAt(run, Steps(run)[n + 1])
    end
    if moved then Announce() end
end

local function Prev()
    local _, n, _, run = Current()
    if not run then return end
    local steps = Steps(run)
    SetAt(run, steps[math.max(1, n - 1)])
    Announce()
end

local function CycleRun()
    if db.mode then return SetMode(nil) end  -- out of a live mode, back to the run you had
    local runs = Runs()
    for i, r in ipairs(runs) do
        if r.id == db.active then
            db.active = runs[i % #runs + 1].id
            break
        end
    end
    Announce()
end

-- the run name opens a list of runs to pick from (the game's own menu), each with how far along it is, and a way
-- to start the current one over; without the menu, it steps to the next run
local function PickRun(owner)
    if not (MenuUtil and MenuUtil.CreateContextMenu) then return CycleRun() end
    MenuUtil.CreateContextMenu(owner, function(_, root)
        root:CreateTitle("Live from where you stand")
        root:CreateRadio("Quest mode: shortest walk through your quests", function() return db.mode == "quest" end,
            function() SetMode("quest") end)
        root:CreateRadio("Gather mode: herbs and ore near you", function() return db.mode == "gather" end,
            function() SetMode("gather") end)
        root:CreateDivider()
        root:CreateTitle("Pick a run")
        for _, r in ipairs(Runs()) do
            local steps = Steps(r)
            local at, n = db.at[r.id], 1
            for i, s in ipairs(steps) do if s.id == at then n = i end end
            local label = r.name .. (at == "done" and "  |cff33ff33done|r" or ("  (%d/%d)"):format(n, #steps))
            root:CreateRadio(label, function() return not db.mode and r.id == db.active end, function()
                db.active = r.id
                if db.mode then SetMode(nil, true) end
                Announce()
            end)
        end
        local run = ActiveRun()
        if run and run.live then
            root:CreateDivider()
            root:CreateButton("Work the route out again from here", function()
                dirty = true
                Rebuild()
                Announce()
            end)
        elseif run then
            root:CreateDivider()
            root:CreateButton(("Start %s over"):format(run.name), function()
                db.at[run.id] = nil
                Print(run.name .. " starts over")
                Announce()
            end)
        end
    end)
end

local function Fix(step, run, mapID, x, y)
    db.fixes[run.id] = db.fixes[run.id] or {}
    db.fixes[run.id][step.id] = { map = mapID, x = x, y = y }
end

-- the current step moves to where you're standing, on the step's own map
local function Here(quiet)
    local step, _, _, run = Current()
    if not step then return end
    if run.live then
        if not quiet then Print("a live mode's stops come from the game, so there's nothing to fix") end
        return
    end
    local p = C_Map.GetPlayerMapPosition(step.map, "player")
    if not p then
        if not quiet then Print("you're not on " .. MapName(step.map)) end
        return
    end
    local x, y = p:GetXY()
    Fix(step, run, step.map, x * 100, y * 100)
    if not quiet then Print(("%s set to %.1f, %.1f"):format(step.title, x * 100, y * 100)) end
end

-- a trainer's window opened: if it's near the step (or the step had no spot yet and you're on its map), this is
-- the step's trainer. Save where they really are; closing the window moves on. Only a stop with something to learn
-- is a trainer's: a vendor or quest stop nearby stays put (22 Dec: a cooking trainer took an alchemy seller's place).
local function TrainerShown()
    local step = Current()
    trainerStep = nil
    if not (step and step.learn) then return end
    local yards = Yards(step)
    if (yards and yards <= TRAINER_YARDS) or (not step.x and C_Map.GetPlayerMapPosition(step.map, "player")) then
        Here(true)
        trainerStep = step.id
        Print("learn " .. step.learn .. ", then close the window")
    end
end

local function TrainerClosed()
    local step = Current()
    if step and trainerStep == step.id then
        Voice("done")
        Next()
    end
    trainerStep = nil
end

-- a map pin you drop (ctrl-click on the world map) fills in a step that has no coordinates
local function AdoptPin()
    local step, _, _, run = Current()
    local pin = C_Map.GetUserWaypoint and C_Map.GetUserWaypoint()
    if step and pin and not step.x then
        local x, y = pin.position:GetXY()
        Fix(step, run, pin.uiMapID, x * 100, y * 100)
        Print(("%s set from your map pin"):format(step.title))
    end
end

-- Catch-up --------------------------------------------------------------------------------------------------
-- Gold work piles up while you play: sold auctions, concentration, cooldowns, crafts to make and stock to post.
-- The catch-up line sums it (minutes and gold), and clicking it builds a run from where you stand: mailbox,
-- auction house, crafting, auction house, each step done when you close that window. It speaks up in chat only
-- when something is about to go to waste: concentration nearly full, or a cooldown ready.

local CONC_PER_HOUR = 10   -- about 240 a day (WowCarry's Midnight guide), so an empty pool fills in about 4 days
local CONC_URGENT = 0.9    -- this full, it's about to be wasted
local RUN_YARDS = 7        -- yards a second on foot, for the time estimate
local AH_CUT = 0.95
local SEED = {  -- places known before you've opened them (Dornogal); the rest are learned as you use them
    ah = { { map = 2339, x = 55.8, y = 48.7 } },
    craft = { { map = 2339, x = 49.6, y = 71.0 } },
}
local NAMES = { mail = "Mailbox", ah = "Auction House", craft = "Crafting" }
local LEARN_ON = { MAIL_SHOW = "mail", AUCTION_HOUSE_SHOW = "ah", TRADE_SKILL_SHOW = "craft" }
local DONE_ON = { mail = "MAIL_CLOSED", ah = "AUCTION_HOUSE_CLOSED", craft = "TRADE_SKILL_CLOSE" }
local queue  -- the queue you're in, from Queues below

local function LedgerKey()
    return UnitName("player") .. "-" .. (GetNormalizedRealmName and GetNormalizedRealmName() or GetRealmName())
end

local function Gold(copper)
    local g = (copper or 0) / 10000
    return g >= 1000 and ("%.0fk"):format(g / 1000) or ("%dg"):format(g)
end

local function Clock(seconds)
    if not seconds then return "?" end
    seconds = math.max(0, math.floor(seconds + 0.5))
    if seconds >= 3600 then return ("%dh%02d"):format(seconds / 3600, (seconds % 3600) / 60) end
    return ("%d:%02d"):format(seconds / 60, seconds % 60)
end

-- remember where you opened a mailbox, the auction house or your profession: one spot per 30 yards
local function LearnPlace(kind)
    if IsInInstance() then return end
    local mapID = C_Map.GetBestMapForUnit("player")
    local p = mapID and C_Map.GetPlayerMapPosition(mapID, "player")
    if not p then return end
    local x, y = p:GetXY()
    local spot = { map = mapID, x = x * 100, y = y * 100, t = time() }
    local list = db.places[kind] or {}
    db.places[kind] = list
    for i, q in ipairs(list) do
        local yards = q.map == mapID and Yards(q)
        if yards and yards < 30 then list[i] = spot; return end
    end
    list[#list + 1] = spot
end

-- the nearest known place of a kind on your continent, else the one used last
local function Nearest(kind)
    local best, bestYards, latest
    for _, list in ipairs({ db.places[kind] or {}, SEED[kind] or {} }) do
        for _, q in ipairs(list) do
            local y = Yards(q)
            if y and (not bestYards or y < bestYards) then best, bestYards = q, y end
            if not latest or (q.t or 0) > (latest.t or 0) then latest = q end
        end
    end
    return best or latest, bestYards
end

local function Between(a, b)
    local ac, ax, ay = World(a.map, a.x / 100, a.y / 100)
    local bc, bx, by = World(b.map, b.x / 100, b.y / 100)
    if ac and bc and ac == bc then return math.sqrt((ax - bx) ^ 2 + (ay - by) ^ 2) end
end

-- What's piled up: the steps to clear it, gold, concentration, and what's about to go to waste
local function Pot()
    local L, key, now = ProfessionLedgerDB or {}, LedgerKey(), time()
    local pot = { gold = 0, conc = {}, ready = {}, urgent = {}, steps = {} }
    local auctions = L.auctions and L.auctions[key]
    local mail = L.mail and L.mail[key]
    local sold, active = 0, 0
    for _, a in ipairs(auctions and auctions.list or {}) do
        if a.status == 1 then sold = sold + (a.buyout or 0) * AH_CUT elseif a.status == 0 then active = active + 1 end
    end
    -- gold in the mail: what the mailbox last showed if that's newer than the auctions, else what's sold since
    local mailGold = (mail and mail.t >= (auctions and auctions.t or 0)) and mail.money or sold
    local mailWaiting = (HasNewMail and HasNewMail()) or mailGold > 0 or (mail and (mail.ah or 0) > 0)
    for _, c in pairs(L.concentration and L.concentration[key] or {}) do
        local q = math.min(c.max, c.q + (now - c.t) / 3600 * CONC_PER_HOUR)
        local e = { name = c.name or "Concentration", pct = q / c.max, full = now + (c.max - q) / CONC_PER_HOUR * 3600 }
        pot.conc[#pot.conc + 1] = e
        if e.pct >= CONC_URGENT then pot.urgent[#pot.urgent + 1] = ("%s %d%%"):format(e.name, e.pct * 100) end
    end
    table.sort(pot.conc, function(a, b) return a.pct > b.pct end)
    for _, cd in pairs(L.cooldowns and L.cooldowns[key] or {}) do
        if cd.readyAt and cd.readyAt <= now then
            pot.ready[#pot.ready + 1] = cd.name
            pot.urgent[#pot.urgent + 1] = cd.name .. " ready"
        end
    end
    local t = ProfessionQueueAPI and ProfessionQueueAPI.Todo() or {}
    local buy, craft, post = t.buy or 0, (t.craft or 0) > 0 or #pot.ready > 0, t.post or 0
    pot.gold = mailGold + (t.stock or 0) + (t.profit or 0) * 10000
    local function Step(kind, what, note, seconds)
        pot.steps[#pot.steps + 1] = { kind = kind, what = what, note = note, seconds = seconds }
    end
    if mailWaiting then Step("mail", "collect", "Next in ProfessionQueue takes the auction house mail", 20) end
    -- a reagent a vendor sells cheaper than the AH: said up front, since it's a trip of its own
    if t.vendor and #t.vendor > 0 and craft then pot.vendor = table.concat(t.vendor, ", ") end
    if buy > 0 and craft then Step("ah", "buy", ("Next buys what the crafts are short of (%d)"):format(buy), 15 * buy) end
    if craft then
        local what = (t.craft or 0) > 0 and ("%d to make"):format(t.craft) or ""
        if #pot.ready > 0 then what = what .. (what ~= "" and "; " or "") .. table.concat(pot.ready, ", ") end
        Step("craft", "craft", (pot.vendor and ("Fetch " .. pot.vendor .. " first. ") or "") .. "Next crafts, one per click: "
            .. what, 10 + 5 * (t.craft or 0))
    end
    if post > 0 or active > 0 or craft or buy > 0 then
        local bits = {}
        if buy > 0 and not craft then bits[#bits + 1] = ("buy %d"):format(buy) end
        if post > 0 or craft then bits[#bits + 1] = "post" end
        if active > 0 then bits[#bits + 1] = ("check %d listings for undercuts"):format(active) end
        Step("ah", table.concat(bits, ", "), "Next until it says there's nothing left",
            15 * post + 8 * active + (craft and 15 or 0) + (not craft and 15 * buy or 0))
    end
    return pot
end

-- The run for what's piled up. With fit (seconds before a queue pops), only steps in this city that fit.
local function BuildCatchUp(fit)
    local pot = Pot()
    local steps, total, from = {}, 0, nil
    local mapNow = C_Map.GetBestMapForUnit("player")
    for i, s in ipairs(pot.steps) do
        local place, yards = Nearest(s.kind)
        if place and from then yards = Between(from, place) end
        local seconds = s.seconds + (yards and yards / RUN_YARDS or 30)
        if fit and not (place and place.map == mapNow and total + seconds <= fit) then break end
        total = total + seconds
        steps[#steps + 1] = { id = ("c%d-%s"):format(i, s.kind), map = place and place.map or mapNow or 0,
            x = place and place.x, y = place and place.y, title = ("%s: %s"):format(NAMES[s.kind], s.what),
            note = s.note, doneOn = DONE_ON[s.kind], seconds = seconds,
            hint = not place and ("Find a %s; Wayfinder remembers it once you open it"):format(NAMES[s.kind]:lower()) }
        from = place or from
    end
    db.catchup = { id = "catch-up", name = "Catch-up", steps = steps, built = time(), seconds = total }
    db.at["catch-up"] = nil
    db.parked = nil
    if #steps > 0 then
        if db.active ~= "catch-up" then db.returnTo = db.active end -- where a finished catch-up hands you back
        db.active = "catch-up"
    end
    return pot, steps, total
end

-- the line under the run name: what catching up takes and pays, and the fullest concentration
local function Summary(pot)
    local secs = 0
    for _, s in ipairs(pot.steps) do secs = secs + s.seconds end
    local bits = {}
    if #pot.steps > 0 then
        bits[1] = ("Catch-up: %d min"):format(math.max(1, math.floor(secs / 60 + 0.5)))
        if pot.gold > 0 then bits[#bits + 1] = "~" .. Gold(pot.gold) end
    else
        bits[1] = "Caught up"
    end
    local c = pot.conc[1]
    if c then
        local when = c.pct >= 1 and "full now" or c.full - time() < 86400 and ("full in %dh"):format((c.full - time()) / 3600)
            or ("full %s"):format(date("%a", c.full))
        bits[#bits + 1] = ("%s %d%% (%s)"):format(c.name:match("(%S+)$"), c.pct * 100, when)
    end
    return table.concat(bits, " · ")
end

local lineAt = -10
function CatchLine(force)
    if not catchButton or (not force and GetTime() - lineAt < 5) then return end
    lineAt = GetTime()
    local text = Summary(Pot())
    if queue and not queue.popped then
        text = ("|cff66ccffQueue ~%s|r · "):format(Clock(queue.left)) .. text
    end
    catchButton:SetText(text)
end

local function CatchUp()
    local pot, steps, total = BuildCatchUp(queue and not queue.popped and queue.left or nil)
    if #steps == 0 then
        return Print(#pot.steps > 0 and "nothing fits before the queue pops; it'll keep" or "caught up: nothing waiting")
    end
    if db.mode then SetMode(nil, true) end  -- the errands take over from a live mode
    local names = {}
    for _, s in ipairs(steps) do names[#names + 1] = s.title end
    Print(("Catch-up, about %s: %s"):format(Clock(total), table.concat(names, "; ")))
    if pot.vendor then Print(("Cheaper from a vendor than the AH, so not bought there: %s."):format(pot.vendor)) end
    CatchLine(true)
    Announce()
end

-- in chat only when something would go to waste
local function Nag()
    local pot = Pot()
    if #pot.urgent > 0 then
        Print(("%s. %s; click the catch-up line."):format(Summary(pot), table.concat(pot.urgent, ", ")))
    end
end

-- Queues ----------------------------------------------------------------------------------------------------
-- In a dungeon or PvP queue, the catch-up offers only what's in this city and fits before the pop. Every wait
-- is logged against Blizzard's estimate, so the estimate becomes yours: the median of your last waits for that
-- queue and role. What you collect and list while waiting is tallied, so you see what your queues have paid.
-- A pop parks the run; it picks up where it was when you're back.

local QUEUE_HISTORY, QUEUE_TRUST = 20, 3 -- waits kept per queue; how many before yours replace Blizzard's
local PARK = {
    "The queue calls. Your errands will keep. Your enemies will not.",
    "Leave the gold. Blood first, then the auction house.",
    "Finally. Something worth doing.",
}

local function Median(t)
    local s = {}
    for i, v in ipairs(t) do s[i] = v end
    table.sort(s)
    local n = #s
    return n % 2 == 1 and s[(n + 1) / 2] or (s[n / 2] + s[n / 2 + 1]) / 2
end

local function Mine(key)
    local h = db.queues[key]
    return h and #h >= QUEUE_TRUST and Median(h) or nil
end

-- the queue with the soonest expected pop (key, label, waited, Blizzard's estimate, yours, left), and whether
-- one has popped
local function QueueNow()
    local found, popped
    local function Consider(key, label, waited, est)
        local mine = Mine(key)
        local left = (mine or est) and math.max(0, (mine or est) - waited)
        if not found or (left or math.huge) < (found.left or math.huge) then
            found = { key = key, label = label, waited = waited, est = est, mine = mine, left = left }
        end
    end
    if GetLFGMode then
        local _, tank, healer = GetLFGRoles()
        local role = tank and "tank" or healer and "healer" or "dps"
        for cat = 1, NUM_LE_LFG_CATEGORYS or 7 do
            local mode = GetLFGMode(cat)
            if mode == "proposal" then
                popped = true
            elseif mode == "queued" then
                local s = { GetLFGQueueStats(cat) }
                local name, myWait, queuedTime = s[11], s[16], s[17]
                Consider(("lfg:%s:%s"):format(name or cat, role), name or "the dungeon queue",
                    queuedTime and GetTime() - queuedTime or 0, myWait and myWait > 0 and myWait or nil)
            end
        end
    end
    for i = 1, GetMaxBattlefieldID and GetMaxBattlefieldID() or 0 do
        local status, mapName, _, _, _, _, _, role = GetBattlefieldStatus(i)
        if status == "confirm" then
            popped = true
        elseif status == "queued" then
            local est = GetBattlefieldEstimatedWaitTime(i)
            Consider(("pvp:%s:%s"):format(mapName or i, role or "any"), mapName or "PvP",
                (GetBattlefieldTimeWaited(i) or 0) / 1000, est and est > 0 and est / 1000 or nil)
        end
    end
    return found, popped
end

local function Listed() return ProfessionQueueAPI and ProfessionQueueAPI.listed or 0 end

local function Popped()
    queue.popped = true
    local waited = time() - queue.started
    local h = db.queues[queue.key] or {}
    db.queues[queue.key] = h
    h[#h + 1] = waited
    if #h > QUEUE_HISTORY then table.remove(h, 1) end
    Print(("%s popped after %s. Blizzard said %s%s."):format(queue.label, Clock(waited), Clock(queue.est),
        queue.mine and (", your history said " .. Clock(queue.mine)) or ""))
    local gold, listed = math.max(0, GetMoney() - queue.money), Listed() - queue.listed
    if gold + listed > 0 then
        db.queuePaid = (db.queuePaid or 0) + gold + listed
        Print(("That wait paid %s collected and %s listed. Your queues have paid %s so far."):format(Gold(gold),
            Gold(listed), Gold(db.queuePaid)))
    end
    if db.active == "catch-up" and db.at["catch-up"] ~= "done" and db.catchup and #db.catchup.steps > 0 then
        db.parked = true
        Laezel(PARK[math.random(#PARK)])
    end
end

local function QueueTick()
    local q, popped = QueueNow()
    if queue and popped and not queue.popped then
        Popped()
    elseif q and queue and queue.popped and not popped then
        queue.popped = false  -- the group fell through: back in line
    elseif q and not queue then
        queue = { key = q.key, label = q.label, started = time() - q.waited, est = q.est, mine = q.mine,
                  money = GetMoney(), listed = Listed(), left = q.left }
        local h = db.queues[q.key]
        Print(("Queued for %s. Blizzard says %s%s."):format(q.label, Clock(q.est), q.mine
            and ("; your last %d waits say %s"):format(#h, Clock(q.mine)) or ""))
        CatchUp()
    elseif not q and not popped then
        queue = nil
    end
    if queue and q then queue.left = q.left end
end

-- a catch-up step whose window you just closed is done; finishing before the pop gets the peon's approval
local function WindowClosed(event)
    local step, _, _, run = Current()
    if not (step and step.doneOn == event and run.id == "catch-up") then return end
    Next()
    if db.at["catch-up"] == "done" and queue and not queue.popped then
        Voice("done")
        db.beatPop = (db.beatPop or 0) + 1
        Print(("Caught up with %s to spare before the pop (%d times now)."):format(Clock(queue.left), db.beatPop))
    end
end

-- Frame -----------------------------------------------------------------------------------------------------

-- text gets a 1px outline all round rather than an offset shadow, so it reads even when faint
local function Outline(t)
    if not (t and t.GetFont and t.SetFont) then return end
    local path, size = t:GetFont()
    if path then t:SetFont(path, size, "OUTLINE") end
    if t.SetShadowOffset then t:SetShadowOffset(0, 0) end
end

-- At rest the red panel buttons and the gold text sit at SOFT and the rest of the text at REST_TEXT (on top of
-- the frame's own alpha, which the wisp keeps high so it glows): there, not shouting. With the mouse on
-- Wayfinder, all of it comes up to full. Buttons fit their text, PAD wide on each side.
local SOFT, REST_TEXT, PAD, MIN_W = 0.4, 0.8, 10, 44
local soft, plain, arts = {}, {}, {}  -- gold text, other text and labels, button art
local function Fit(b)
    local fs = b.GetFontString and b:GetFontString()
    local w = fs and fs.GetStringWidth and fs:GetStringWidth()
    if w then b:SetWidth(math.max(MIN_W, math.ceil(w) + 2 * PAD)) end
end
local function Button(label, width, onClick, fixed)
    local b = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
    b:SetSize(width, 20)
    local setText = b.SetText
    -- every new label refits the button, unless its width is fixed (the fold button)
    b.SetText = function(self, text) setText(self, text); if not fixed then Fit(self) end end
    b:SetText(label)
    b:SetScript("OnClick", onClick)
    for _, r in ipairs({ b:GetRegions() }) do
        if r.GetObjectType and r:GetObjectType() == "Texture" then r:SetAlpha(SOFT); arts[#arts + 1] = r end
    end
    local fs = b.GetFontString and b:GetFontString()
    Outline(fs)
    if fs and fs.SetAlpha then fs:SetAlpha(REST_TEXT); plain[#plain + 1] = fs end
    return b
end
local hovered
function Chrome(on)  -- everything to full while the mouse is on Wayfinder, back down when it leaves
    if on == hovered then return end
    hovered = on
    for _, r in ipairs(arts) do r:SetAlpha(on and 1 or SOFT) end
    for _, t in ipairs(soft) do t:SetAlpha(on and 1 or SOFT) end
    for _, t in ipairs(plain) do t:SetAlpha(on and 1 or REST_TEXT) end
end

-- Folding (30 Nov 2026, Luke: "making wayfinder collapsible"; two levels on 12 Dec: "collapse down to a wisp
-- animation for night elf ... and a bone for an orc"). Three levels, remembered per character in db.foldBy:
--   0: everything;
--   1: the arrow and the title (the fold button at the top right, or /wf fold);
--   2: only the guide itself, the wisp for a night elf, the bone for an orc, the arrow for anyone else
--      (the fold button again, or /wf fold). Clicking it unfolds back to everything.
local folds, foldButton = {}, nil
local FOLD_LABEL = { [0] = "-", [1] = "o" }

--- Fold Wayfinder to one of its three levels.
-- Args:
--   level: 0 (everything), 1 (the arrow and the title) or 2 (only the wisp, bone or arrow); nil means 0.
local function Fold(level)
    level = tonumber(level) or 0
    db.fold = level > 0 and level or nil
    db.foldBy = db.foldBy or {}
    db.foldBy[CharKey()] = db.fold
    for _, r in ipairs(folds) do if level >= 1 then r:Hide() else r:Show() end end
    for _, r in ipairs({ title, who, foldButton, ns.titleClick }) do if level == 2 then r:Hide() else r:Show() end end
    if frame then
        if level == 2 then frame:SetSize(SIZE, SIZE) else frame:SetSize(250, level == 1 and SIZE + 24 or SIZE + 114) end
    end
    if foldButton and level < 2 then foldButton:SetText(FOLD_LABEL[level]) end
    if arrow then ApplyLook(); Point() end  -- the arrow, wisp or bone takes over; the next tick points it again
end
ns.Fold = Fold

--- One step further down: everything, then the arrow and title, then only the guide, then everything again.
local function FoldNext() Fold(((db.fold or 0) + 1) % 3) end

-- Click a quest stop's title or note to open that quest in the game's quest log (28 Dec 2026, Luke: "clicking that
-- should bring up the quest"). Any other stop's text clicks like the rest of Wayfinder.

local asked = {}  -- quests whose names have been asked for

--- The quest the current stop is about.
-- Returns:
--   the quest id and the stop, or nil when there is no stop or it isn't about a quest.
function ns.StopQuest()
    local step = Current()
    if not step then return nil end
    return step.quest or step.turnin or tonumber((tostring(step.id or "")):match("^q(%d+)$")), step
end

--- How far along a quest is, from the game itself.
-- Args:
--   id: the quest id.
-- Returns:
--   "handed in", "done" (everything asked for is done and it can be handed in), or nil.
function ns.QuestState(id)
    if ns.HandedIn(id) then return "handed in" end
    local Q = C_QuestLog
    local done = Q.ReadyForTurnIn and Call(Q.ReadyForTurnIn, id)
    if (done == nil or Secret(done)) and Q.IsComplete then done = Call(Q.IsComplete, id) end
    if not Secret(done) and done == true then return "done" end
end

--- The stop of the current run where a quest is picked up (2 Jan 2027: five stops in a den said "not in your log" and
-- none said that the druid at stop 2 gives the quest).
-- Args:
--   id: the quest.
-- Returns:
--   the stop's number, or nil when no stop says it gives the quest (`takes`, one id or a list).
function ns.GiverStop(id)
    local run = ActiveRun()
    for n, s in ipairs(run and Steps(run) or {}) do
        for _, given in ipairs(type(s.takes) == "table" and s.takes or { s.takes }) do
            if given == id then return n end
        end
    end
end

--- The name of a stop's quest, to go after its title (1 Jan 2027: "Give the quest name next to the yellow writing"),
-- marked once it's finished ("if I have definitely done the quest can you mark/highlight/colour change it").
-- Args:
--   step: the stop.
-- Returns:
--   the name after a dash, white while there's work left, green with a tick and a word once it's done or handed in.
--   The name is left out when the title already has it, or while the game is still fetching it (it's asked for, and
--   there on a later tick). Nothing at all when the stop has no quest.
function ns.QuestWords(step)
    local id = step.quest or step.turnin or tonumber((tostring(step.id or "")):match("^q(%d+)$"))
    local Q = C_QuestLog
    if not id or not Q then return "" end
    local name = Q.GetTitleForQuestID and Call(Q.GetTitleForQuestID, id)
    if not name or name == "" then
        if Q.RequestLoadQuestByID and not asked[id] then asked[id] = true Call(Q.RequestLoadQuestByID, id) end
        name = ""
    elseif (step.title or ""):lower():find(name:lower(), 1, true) then
        name = ""
    else
        name = "- " .. name
    end
    local state = not (step.title or ""):find("^Turn in: ") and ns.QuestState(id)  -- the live quest list says it already
    if state then
        return (name ~= "" and " |cff33ff33" .. name .. "|r" or "")
            .. " |TInterface\\RaidFrame\\ReadyCheck-Ready:14|t |cff33ff33" .. state .. "|r"
    end
    -- a stop to hand in a quest you never took (2 Jan 2027: "Do I not have the quest"): say so, don't just name it
    if step.turnin and Q.GetLogIndexForQuestID and not Call(Q.GetLogIndexForQuestID, id) then
        local giver = ns.GiverStop(id)
        return (name ~= "" and " |cffffffff" .. name .. "|r" or "") .. " |cffff9933("
            .. (giver and "not picked up yet: stop " .. giver or "not in your log") .. ")|r"
    end
    return name ~= "" and (" |cffffffff" .. name .. "|r") or ""
end

--- Opens the current stop's quest in the quest log, or says in chat why it can't.
-- Returns:
--   true if the stop is about a quest, false if it isn't (so the click means something else).
function ns.OpenStopQuest()
    local id, step = ns.StopQuest()
    if not id then return false end
    local Q = C_QuestLog
    if ns.HandedIn(id) then
        Print(("%s is handed in, so it's no longer in your quest log."):format(step.title))
    elseif Q and Q.GetLogIndexForQuestID and not Call(Q.GetLogIndexForQuestID, id) then
        Print(("%s isn't in your quest log. Pick it up from its giver first."):format(step.title))
    elseif InCombatLockdown and InCombatLockdown() then
        Print("The quest log can't be opened from here in a fight. Click again afterwards.")
    elseif QuestMapFrame_OpenToQuestDetails then
        QuestMapFrame_OpenToQuestDetails(id)
    end
    return true
end

--- Lays a click area over one line of Wayfinder's text. Dragging it still moves Wayfinder.
-- Args:
--   text: the font string to cover.
-- Returns:
--   the button.
function ns.TextClick(text)
    local b = CreateFrame("Button", nil, frame)
    b:SetAllPoints(text)
    b:RegisterForDrag("LeftButton")
    b:SetScript("OnDragStart", function() frame:GetScript("OnDragStart")(frame) end)
    b:SetScript("OnDragStop", function() frame:GetScript("OnDragStop")(frame) end)
    b:SetScript("OnClick", function() if not ns.OpenStopQuest() then Poke() end end)
    b:SetScript("OnEnter", function(self)
        if not ns.StopQuest() then return end
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:AddLine("Click to open this quest", 1, 1, 1)
        GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
    return b
end

local function Build()
    frame = CreateFrame("Frame", "WayfinderFrame", UIParent)
    frame:SetSize(250, SIZE + 114)
    frame:SetPoint(db.point or "TOP", UIParent, db.relPoint or "TOP", db.x or 0, db.y or -120)
    frame:SetAlpha(ALPHA)
    frame:SetMovable(true); frame:EnableMouse(true); frame:SetClampedToScreen(true)
    frame:RegisterForDrag("LeftButton")
    local dragged
    frame:SetScript("OnMouseDown", function() dragged = false end)
    frame:SetScript("OnMouseUp", function(_, button)
        if button == "LeftButton" and not dragged then
            if db.fold == 2 then Fold(0) else Poke() end  -- folded all the way down, a click opens it out again
        end
    end)
    frame:SetScript("OnDragStart", function(self) dragged = true; self:StartMoving() end)
    frame:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        local point, _, relPoint, x, y = self:GetPoint()
        db.point, db.relPoint, db.x, db.y = point, relPoint, x, y
    end)

    -- the shadow is a black 1px rim rather than an offset copy: at 50% a copy underneath would show through
    -- the arrow and darken it, and a rim never overlaps it
    shadow = frame:CreateTexture(nil, "ARTWORK", nil, 0)
    shadow:SetTexture(EDGE); shadow:SetSize(SIZE, SIZE)
    shadow:SetPoint("TOP", frame, "TOP", 0, 0)
    shadow:SetVertexColor(0, 0, 0, 1)
    arrow = frame:CreateTexture(nil, "ARTWORK", nil, 1)
    arrow:SetTexture(ARROW); arrow:SetSize(SIZE, SIZE)
    arrow:SetPoint("TOP", frame, "TOP", 0, 0)
    -- themed to the character: the arrow takes your class colour, and a tag above it says who's playing and
    -- whose run this is
    for i = 1, MOTES do
        local m = frame:CreateTexture(nil, "OVERLAY")
        m:SetTexture(MOTE); m:SetBlendMode("ADD")
        local size = 6 + 2 * (i % 3)
        m:SetSize(size, size)
        m:Hide()
        motes[i] = m
    end
    bone = frame:CreateTexture(nil, "ARTWORK", nil, 2)
    bone:SetTexture(BONE); bone:SetSize(SIZE, SIZE)
    bone:SetPoint("TOP", frame, "TOP", 0, 0)
    bone:Hide()
    ApplyLook()

    local function Text(font, anchor, gap)
        local t = frame:CreateFontString(nil, "OVERLAY", font)
        t:SetPoint("TOP", anchor, "BOTTOM", 0, gap)
        t:SetShadowOffset(1, -1); t:SetShadowColor(0, 0, 0, 1)
        Outline(t)
        if t.SetAlpha then t:SetAlpha(REST_TEXT) end
        plain[#plain + 1] = t
        return t
    end
    title = Text("GameFontNormal", arrow, -2)
    plain[#plain] = nil; soft[#soft + 1] = title; title:SetAlpha(SOFT)  -- the gold title, softened like the buttons
    learn = Text("GameFontHighlightSmall", title, -2)
    info = Text("GameFontHighlightSmall", learn, -2)
    who = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    who:SetPoint("BOTTOM", arrow, "TOP", 0, 2)
    who:SetShadowOffset(1, -1); who:SetShadowColor(0, 0, 0, 1)
    Outline(who)
    if who.SetAlpha then who:SetAlpha(SOFT) end
    soft[#soft + 1] = who

    local back = Button("< Back", 80, Prev)
    nextButton = Button("Next", 80, Next)
    runButton = Button("", 250, function(self) PickRun(self) end)
    back:SetPoint("TOPRIGHT", info, "BOTTOM", -2, -4)
    nextButton:SetPoint("TOPLEFT", info, "BOTTOM", 2, -4)
    runButton:SetPoint("TOP", info, "BOTTOM", 0, -27)
    catchButton = Button("", 250, CatchUp)
    catchButton:SetPoint("TOP", runButton, "BOTTOM", 0, -2)
    -- the mode toggle, beside Next: left-click goes round Quest, Gather, Fun and Vendor, right-click goes back to the runs
    modeButton = Button("Modes", 80, function(_, button)
        if button == "RightButton" then SetMode(nil) else ModeCommand("") end
    end)
    modeButton:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    modeButton:SetPoint("LEFT", nextButton, "RIGHT", 4, 0)
    modeButton:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:AddLine("Left-click: Quest, Gather, Fun, Vendor in turn", 1, 1, 1)
        GameTooltip:AddLine("Right-click: back to your runs", 1, 1, 1)
        GameTooltip:Show()
    end)
    modeButton:SetScript("OnLeave", function() GameTooltip:Hide() end)
    ModeLabel()

    ns.titleClick, ns.noteClick = ns.TextClick(title), ns.TextClick(learn)
    folds = { learn, ns.noteClick, info, back, nextButton, runButton, catchButton, modeButton }
    foldButton = Button("-", 20, FoldNext, true)
    foldButton:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, 0)
    foldButton:SetScript("OnEnter", function(self)
        local guide = Wisp() and "the wisp" or "the arrow"
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:AddLine(db.fold == 1 and ("Fold again: only " .. guide .. ". Click it to open Wayfinder out again")
            or "Fold: just the arrow and the title", 1, 1, 1)
        GameTooltip:Show()
    end)
    foldButton:SetScript("OnLeave", function() GameTooltip:Hide() end)
    Fold(db.fold)

    local elapsed, queueAt = 0, 0
    frame:SetScript("OnUpdate", function(_, dt)
        elapsed = elapsed + dt
        if elapsed < TICK then return end
        queueAt = queueAt + elapsed
        elapsed = 0
        if queueAt >= 1 then queueAt = 0; QueueTick() end
        LiveTick()
        Update()
        Animate()
        CatchLine()
        ns.trail.Draw()
    end)
    frame:HookScript("OnHide", ns.trail.Clear)
    if db.hidden then frame:Hide() end
end

-- Slash commands, for the odd thing the buttons don't do ----------------------------------------------------

--- For other addons: makes one place the current stop, on any map. A new place replaces the last one sent this way.
-- Args:
--   map: the ui map id.
--   x, y: where on it, in map percent.
--   title: what to call the stop.
-- Returns:
--   true once Wayfinder has it, false if it isn't ready.
function WayfinderGo(map, x, y, title)
    if not (db and db.custom and map and x and y) then return false end
    if db.mode then SetMode(nil, true) end
    local steps = db.custom.steps
    for i = #steps, 1, -1 do
        if steps[i].sent then table.remove(steps, i) end
    end
    local step = { id = "sent-" .. time() .. "-" .. #steps, map = map, x = x, y = y, title = title or "A place", sent = true }
    steps[#steps + 1] = step
    db.active = db.custom.id
    SetAt(db.custom, step)
    db.hidden = false
    frame:Show()
    Announce()
    return true
end

SLASH_WAYFINDER1 = "/wf"
SlashCmdList.WAYFINDER = function(msg)
    local cmd, rest = (msg or ""):match("^%s*(%S*)%s*(.-)%s*$")
    cmd = cmd:lower()
    if cmd == "next" then Next()
    elseif cmd == "prev" or cmd == "back" then Prev()
    elseif cmd == "here" then Here()
    elseif cmd == "run" then CycleRun()
    elseif cmd == "mode" then ModeCommand(rest:lower())
    elseif cmd == "wisp" then
        db.wisp = not Wisp()
        ApplyLook()
        Print(db.wisp and "a wisp will guide you" or "the arrow again")
    elseif cmd == "list" then
        local _, n, _, run = Current()
        if not run then return Print("no runs loaded") end
        for i, s in ipairs(Steps(run)) do
            local where = s.x and ("%s %.1f, %.1f"):format(MapName(s.map), s.x, s.y) or (MapName(s.map) .. ", no coords")
            Print(("%s%d. %s - %s"):format(i == n and "> " or "  ", i, s.title, where))
        end
    elseif cmd == "way" then
        -- /wf way 48.0 35.0 Some title : a waypoint here, added to your own "My waypoints" run and made current
        local x, y, name = rest:match("^([%d%.]+)[,%s]+([%d%.]+)%s*(.*)$")
        local mapID = C_Map.GetBestMapForUnit("player")
        if not (x and mapID) then return Print("usage: /wf way <x> <y> [title]") end
        local steps = db.custom.steps
        local step = { id = "w" .. (#steps + 1) .. "-" .. time(), map = mapID, x = tonumber(x), y = tonumber(y),
                       title = name ~= "" and name or ("%s %s"):format(x, y) }
        steps[#steps + 1] = step
        db.active = db.custom.id
        SetAt(db.custom, step)
        Announce()
    elseif cmd == "restart" then
        local _, _, _, run = Current()
        if run then db.at[run.id], db.fixes[run.id] = nil, nil; Print(run.name .. " restarted, fixes cleared"); Announce() end
    elseif cmd == "sound" then
        db.sound = db.sound == false
        Print("worker sounds " .. (db.sound and "on" or "off"))
    elseif cmd == "voice" then  -- your race's worker, then the peon, then the peasant
        db.voice = (db.voice == nil and "peon") or (db.voice == "peon" and "peasant") or nil
        Print("worker voice: " .. (db.voice or "your race's"))
        Voice("what")
    elseif cmd == "fold" then FoldNext()
    elseif cmd == "hide" then db.hidden = true; frame:Hide()
    elseif cmd == "show" then db.hidden = false; frame:Show()
    else
        Print("Back, Next, and the run name switches runs. Talk to the trainer and close the window: it moves on.")
        Print("/wf list | here (this step is where I stand) | way <x> <y> [title] | restart | sound | voice | fold | hide | show. Drag to move.")
        Print("/wf mode: Quest (your quests, shortest walk), Gather (herbs and ore), Fun and Vendor (today's runs) in turn; /wf mode fun, or off for your runs.")
    end
end

local events = CreateFrame("Frame")
events:RegisterEvent("ADDON_LOADED")
events:RegisterEvent("PLAYER_LOGOUT")
events:RegisterEvent("USER_WAYPOINT_UPDATED")
events:RegisterEvent("PLAYER_ENTERING_WORLD")
events:RegisterEvent("TRAINER_SHOW")
events:RegisterEvent("TRAINER_CLOSED")
for _, e in ipairs({ "MAIL_SHOW", "MAIL_CLOSED", "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_CLOSED", "TRADE_SKILL_SHOW",
                     "TRADE_SKILL_CLOSE", "LFG_UPDATE", "LFG_QUEUE_STATUS_UPDATE", "LFG_PROPOSAL_SHOW",
                     "UPDATE_BATTLEFIELD_STATUS" }) do
    events:RegisterEvent(e)
end
-- what puts a live mode out of date; registered without failing on a client that lacks one
local LIVE_ON = { QUEST_LOG_UPDATE = true, QUEST_WATCH_LIST_CHANGED = true, QUEST_POI_UPDATE = true,
                  ZONE_CHANGED_NEW_AREA = true, SKILL_LINES_CHANGED = true }
for e in pairs(LIVE_ON) do pcall(events.RegisterEvent, events, e) end
pcall(events.RegisterEvent, events, "QUEST_TURNED_IN")
local wasInside
events:SetScript("OnEvent", function(_, event, name)
    if event == "ADDON_LOADED" and name == ADDON then
        WayfinderDB = WayfinderDB or {}
        db = WayfinderDB
        if db.route then  -- the first version's layout: one route, no runs
            db.route, db.at = nil, nil
        end
        db.at = db.at or {}
        db.fixes = db.fixes or {}
        if not db.vendorFixesCleared then  -- once: trainers' windows had moved vendor stops to the trainer
            db.fixes["today-vendor"] = nil
            db.vendorFixesCleared = true
        end
        db.custom = db.custom or { id = "my-waypoints", name = "My waypoints", steps = {} }
        db.chars = db.chars or {}
        db.places = db.places or {}
        db.queues = db.queues or {}
        -- each character keeps its own mode: nil (the runs), "quest" or "gather"
        db.modeBy = db.modeBy or {}
        db.mode = LIVE[db.modeBy[CharKey()]] and db.modeBy[CharKey()] or nil
        -- and its own fold level; the one-level fold before 12 Dec (db.folded) counts as level 1 for everyone
        db.foldBy = db.foldBy or {}
        db.fold = db.foldBy[CharKey()] or (db.folded and 1) or nil
        db.folded = nil
        dirty = true
        if db.active == "lumberjack" and db.started then db.active = db.started end  -- undo the faulty detour
        -- each character keeps its own chosen run (before this, one choice was shared by everyone)
        db.activeBy = db.activeBy or {}
        local me = UnitName("player")
        if db.activeBy[me] then db.active = db.activeBy[me] end
        if ns.START and ns.START ~= db.started then  -- a new run handed over with --start: switch to it once
            for _, r in ipairs(ns.RUNS or {}) do
                if r.id == ns.START and (not r.char or r.char == me) then  -- only on the character it's for
                    db.active, db.started = ns.START, ns.START
                end
            end
        end
        -- today's runs (Today.lua, written by tools/today.py after each logout): a new day's route is switched to
        -- once per character, out of Quest or Gather mode, and started from its first step
        db.todayBy = db.todayBy or {}
        local today = ns.TODAY
        if today and today.stamp and today.start and db.todayBy[me] ~= today.stamp then
            for _, r in ipairs(ns.RUNS or {}) do
                -- progress restarts; your /wf here fixes stay, as step ids (a vendor, the AH, a quest) carry over
                if r.today and (not r.char or r.char == me) then db.at[r.id] = nil end
            end
            for _, r in ipairs(ns.RUNS or {}) do
                if r.id == today.start and (not r.char or r.char == me) then
                    db.todayBy[me], db.active, db.activeBy[me] = today.stamp, r.id, r.id
                    db.mode, db.modeBy[CharKey()] = nil, nil
                    ns.todayNew = r.name
                end
            end
        end
        -- a run made for this character alone (r.once, its own stamp) is switched to once, whatever today's start is
        db.onceBy = db.onceBy or {}
        for _, r in ipairs(ns.RUNS or {}) do
            if r.once and r.char == me and db.onceBy[me] ~= r.once then
                db.onceBy[me], db.active, db.activeBy[me], db.at[r.id] = r.once, r.id, r.id, nil
                db.mode, db.modeBy[CharKey()] = nil, nil
                ns.todayNew = r.name
                break
            end
        end
        Build()
        if ns.todayNew then Print("Today's routes are ready: " .. ns.todayNew .. ". Click the run name for the others.") end
        Announce()
    elseif not db then
        return
    elseif event == "PLAYER_ENTERING_WORLD" then
        -- out of the way in arenas and battlegrounds, back afterwards (unless you hid it yourself)
        local inside, kind = IsInInstance()
        if kind == "arena" or kind == "pvp" then frame:Hide() elseif not db.hidden then frame:Show() end
        RecordTracking()
        -- at login the saved catch-up is rebuilt from what's piled up now (your auctions included), so it
        -- never walks you to work already done; the run you had chosen stays chosen
        if wasInside == nil and db.catchup and not db.parked then
            local active = db.active
            BuildCatchUp()
            if active ~= "catch-up" then db.active = active end
        end
        -- back from an instance: a parked catch-up picks up again from here; otherwise speak up only if
        -- something is going to waste (also at login)
        if not inside and (wasInside or wasInside == nil) then
            if db.parked then
                db.parked = nil
                Print("Back. The catch-up picks up from here.")
                CatchUp()
            else
                Nag()
            end
        end
        wasInside = inside and true or false
        ns.QuestCheck()
    elseif event == "PLAYER_LOGOUT" then
        db.activeBy[UnitName("player")] = db.active
    elseif event == "USER_WAYPOINT_UPDATED" then
        AdoptPin()
    elseif event == "TRAINER_SHOW" then
        TrainerShown()
    elseif event == "TRAINER_CLOSED" then
        TrainerClosed()
    elseif event == "QUEST_TURNED_IN" then
        if name and not Secret(name) then ns.handedIn[name] = true end
        ns.QuestCheck()
    elseif LIVE_ON[event] then
        if event == "QUEST_LOG_UPDATE" then ns.QuestCheck() end
        -- Gather mode only cares about where you are and what you can gather
        if db.mode == "quest" or (event == "ZONE_CHANGED_NEW_AREA" or event == "SKILL_LINES_CHANGED") then dirty = true end
    elseif LEARN_ON[event] then
        LearnPlace(LEARN_ON[event])
    elseif event == "MAIL_CLOSED" or event == "AUCTION_HOUSE_CLOSED" or event == "TRADE_SKILL_CLOSE" then
        WindowClosed(event)
        CatchLine(true)
    else
        QueueTick()
    end
end)

-- Minimap button, in Shan'do's style: half opacity until you point at it, drag to move it round the edge (the
-- angle is kept in the saved variables). The tooltip says which addon and which character.
if Minimap then  -- every client has one; test stubs may not
    local REST, NAME, COLOUR = 0.5, "Wayfinder", "ffd4a017"
    local b = CreateFrame("Button", "WayfinderMinimapButton", Minimap)
    b:SetSize(24, 24)
    b:SetFrameStrata("MEDIUM")
    b:SetFrameLevel(Minimap:GetFrameLevel() + 8)
    b:SetAlpha(REST)
    b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    b:RegisterForDrag("LeftButton")
    local tex = b:CreateTexture(nil, "ARTWORK")
    tex:SetAllPoints()
    tex:SetTexture("Interface\\AddOns\\Wayfinder\\icon")
    local function Saved() WayfinderDB = WayfinderDB or {}; return WayfinderDB end
    local function Place(angle)
        local r = Minimap:GetWidth() / 2 + 6
        b:ClearAllPoints()
        b:SetPoint("CENTER", Minimap, "CENTER", r * math.cos(math.rad(angle)), r * math.sin(math.rad(angle)))
    end
    b:SetScript("OnEnter", function(self)
        self:SetAlpha(1)
        local cc = RAID_CLASS_COLORS and RAID_CLASS_COLORS[select(2, UnitClass("player"))]
        local who = UnitName("player")
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        GameTooltip:AddLine(("|c%s%s|r · %s"):format(COLOUR, NAME, cc and cc.colorStr and ("|c%s%s|r"):format(cc.colorStr, who) or who))
        GameTooltip:AddLine("Left-click: show or hide the arrow", 1, 1, 1)
        GameTooltip:AddLine("Right-click: pick a run, or Quest or Gather mode", 1, 1, 1)
        GameTooltip:AddLine("Drag: move this button", 0.7, 0.7, 0.7)
        GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function(self) self:SetAlpha(REST); GameTooltip:Hide() end)
    b:SetScript("OnClick", function(self, button)
        if button == "RightButton" then PickRun(self)
        else SlashCmdList.WAYFINDER(frame:IsShown() and "hide" or "show") end
    end)
    b:SetScript("OnDragStart", function(self)
        self:SetScript("OnUpdate", function()
            local mx, my = Minimap:GetCenter()
            local cx, cy = GetCursorPosition()
            local s = Minimap:GetEffectiveScale()
            Saved().minimapAngle = math.deg(math.atan2(cy / s - my, cx / s - mx))
            Place(Saved().minimapAngle)
        end)
    end)
    b:SetScript("OnDragStop", function(self) self:SetScript("OnUpdate", nil) end)
    b:RegisterEvent("PLAYER_LOGIN")
    b:SetScript("OnEvent", function() Place(Saved().minimapAngle or 225) end)
end
