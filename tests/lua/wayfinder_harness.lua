-- Wayfinder against a stubbed game: the tour (nearest neighbour, then 2-opt), the Quest and Gather mode toggle
-- and its saving per character, Quest mode's stops from stubbed quest APIs, Gather mode's tint by the next
-- node's kind, and no errors when the APIs are missing or the values secret.
local dir = ...
local ok = 0
local function check(c, msg) assert(c, msg); ok = ok + 1 end

-- Tour.lua alone -------------------------------------------------------------------------------------------

local tns = {}
assert(loadfile(dir .. "/Tour.lua"))("Wayfinder", tns)
local T = tns.Tour
local function P(x, y) return { x = x, y = y } end

-- do segments ab and cd cross (properly, not just touch)?
local function Cross(a, b, c, d)
    local function O(p, q, r) return (q.x - p.x) * (r.y - p.y) - (q.y - p.y) * (r.x - p.x) end
    return O(a, b, c) * O(a, b, d) < 0 and O(c, d, a) * O(c, d, b) < 0
end
local function Crossings(start, path)
    local pts, n = { start }, 0
    for _, p in ipairs(path) do pts[#pts + 1] = p end
    for i = 1, #pts - 1 do
        for j = i + 2, #pts - 1 do
            if Cross(pts[i], pts[i + 1], pts[j], pts[j + 1]) then n = n + 1 end
        end
    end
    return n
end

local S = P(0, 0)
local crossed = { P(2, 2), P(2, 0), P(0, 2) }  -- legs S-(2,2) and (2,0)-(0,2) cross at (1,1)
check(Crossings(S, crossed) == 1, "the test path has one crossing")
local before = T.Length(S, crossed)
T.TwoOpt(S, crossed)
check(Crossings(S, crossed) == 0, "2-opt removes the crossing")
check(T.Length(S, crossed) < before - 1, "and the walk is shorter for it")

local pts = { P(10, 0), P(1, 0), P(5, 5) }
local tour = T.Tour(P(0, 0), pts)
check(tour[1] == pts[2], "the tour starts with the stop nearest you")
check(T.Tour(P(10, 1), pts)[1] == pts[1], "from somewhere else, it starts nearest there")
check(pts[1].x == 10 and pts[2].x == 1 and #pts == 3, "the points given are left as they were")
check(#T.Tour(P(0, 0), {}) == 0, "no points, no tour")

-- A grid walked from a corner: the open tour should not cross itself
local grid = {}
for gx = 0, 4 do for gy = 0, 4 do if gx + gy > 0 then grid[#grid + 1] = P(gx * 7 % 5, gy * 3 % 5) end end end
check(Crossings(P(0, 0), T.Tour(P(0, 0), grid)) == 0, "a 24-point tour has no crossings")

-- The game ----------------------------------------------------------------------------------------------------

local now, chat = 100, {}
function GetTime() return now end
time, date = os.time, os.date
SlashCmdList = {}
DEFAULT_CHAT_FRAME = { AddMessage = function(_, m) chat[#chat + 1] = m end }
local me = "Chalice"
function UnitName() return me end
function GetRealmName() return "Forever" end
function UnitRace() return "Night Elf", "NightElf" end
function UnitClass() return "Druid", "DRUID" end
function UnitSex() return 3 end
function UnitFactionGroup() return "Alliance" end
function IsInInstance() return false end
function GetPlayerFacing() return 0 end
function PlaySoundFile() end
RAID_CLASS_COLORS = { DRUID = { r = 1, g = 0.49, b = 0.04, colorStr = "ffff7c0a" } }

-- one map-% is 10 yards; maps 1438 and 1439 are on Kalimdor (1414), 1453 on the Eastern Kingdoms (1415)
local CONT = { [1438] = 1414, [1439] = 1414, [1453] = 1415 }
local MAPS = { [1438] = { mapType = 3, parentMapID = 1414 }, [1439] = { mapType = 3, parentMapID = 1414 },
               [1453] = { mapType = 3, parentMapID = 1415 }, [1414] = { mapType = 2, parentMapID = 947 },
               [1415] = { mapType = 2, parentMapID = 947 }, [947] = { mapType = 1, parentMapID = 0 } }
local player = { map = 1439, x = 0.25, y = 0.40 }
local SECRET = setmetatable({}, { __tostring = function() return "secret" end })
function CreateVector2D(x, y) return { x = x, y = y } end
C_Map = {
    GetBestMapForUnit = function() return player.map end,
    GetPlayerMapPosition = function() return { GetXY = function() return player.x, player.y end } end,
    GetWorldPosFromMapPos = function(m, v)
        if CONT[m] then return CONT[m], { x = -v.y * 1000, y = -v.x * 1000 } end
    end,
    GetMapInfo = function(m) local i = MAPS[m]; return i and { mapID = m, name = "map" .. m, mapType = i.mapType, parentMapID = i.parentMapID } end,
    GetMapChildrenInfo = function(m) if m == 1414 then return { { mapID = 1438 }, { mapID = 1439 } } end return {} end,
}

local noop = function() end
local function Region(extra)
    local r = extra or {}
    r.shown = true
    function r:Show() self.shown = true end
    function r:Hide() self.shown = false end
    function r:IsShown() return self.shown end
    function r:SetText(t) self.text = t end
    function r:SetVertexColor(cr, cg, cb) self.rgb = { cr, cg, cb } end
    function r:GetFont() return "Fonts\\FRIZQT__.TTF", 12 end
    function r:IsMouseOver() return false end
    function r:GetPoint() return "TOP", nil, "TOP", 0, 0 end
    function r:SetTexture(p) self.tex = p end
    function r:SetRotation(a) self.rot = a end
    return setmetatable(r, { __index = function(_, k) if k:match("^%u") then return noop end end })
end
local wf, textures, fonts, buttons, eventsFrame
function CreateFrame(kind, name)
    local f = Region({ kind = kind, scripts = {} })
    function f:SetScript(k, fn) self.scripts[k] = fn end
    function f:GetScript(k) return self.scripts[k] end
    function f:SetAllPoints(r) self.over = r end
    function f:RegisterEvent(e) if e == "ADDON_LOADED" then eventsFrame = self end end
    function f:CreateTexture() local t = Region(); if self == wf then textures[#textures + 1] = t end; return t end
    function f:CreateFontString() local t = Region(); if self == wf then fonts[#fonts + 1] = t end; return t end
    function f:GetFontString() self.fs = self.fs or Region(); return self.fs end
    if name == "WayfinderFrame" then wf = f end
    if kind == "Button" then buttons[#buttons + 1] = f end
    return f
end
UIParent = Region()
local menu
MenuUtil = { CreateContextMenu = function(owner, gen)
    menu = {}
    local root = { CreateTitle = noop, CreateDivider = noop }
    function root:CreateRadio(label, _, pick) menu[#menu + 1] = { label = label, pick = pick } end
    function root:CreateButton(label, pick) menu[#menu + 1] = { label = label, pick = pick } end
    gen(owner, root)
end }

local function Gather(id, name, steps, extra)
    local r = { id = id, name = name, mode = "gather", steps = steps }
    for k, v in pairs(extra or {}) do r[k] = v end
    return r
end
local RUNS = {
    { id = "trainers", name = "Trainers", steps = { { id = "t1", map = 1439, x = 50, y = 50, title = "A trainer" } } },
    Gather("dark", "Gather: Darkshore", {
        { id = "d0", map = 1439, x = 25.0, y = 40.0, title = "Auberdine: the mailbox, to start" },  -- not a node
        { id = "d1", map = 1439, x = 35.0, y = 40.0, title = "Peacebloom, Darkshore" },
        { id = "d2", map = 1439, x = 45.0, y = 40.0, title = "Copper Vein, Darkshore" },  -- ore by its own name
        { id = "d3", map = 1439, x = 55.0, y = 40.0, title = "Silverleaf, Darkshore" },
    }),
    Gather("mine", "Mine: Darkshore", {
        { id = "m1", map = 1439, x = 45.0, y = 40.0, title = "Copper Vein, Darkshore" },  -- the same spot: once
        { id = "m2", map = 1439, x = 65.0, y = 40.0, title = "Odd find, Darkshore", kind = "herb" },  -- its own kind
    }),
    Gather("tel", "Gather: Teldrassil", { { id = "t1", map = 1438, x = 30, y = 30, title = "Earthroot, Teldrassil" } }),
    Gather("wood", "Lumber: Darkpine", { { id = "w1", map = 1439, x = 30, y = 40, title = "Darkpine, Darkshore" } },
        { item = 1 }),
}

local ns
local function Load(today, stamp)
    textures, fonts, buttons, wf = {}, {}, {}, nil
    ns = { RUNS = RUNS }
    if today then  -- as Today.lua does: today's runs first, and the stamp of this day's route
        ns.RUNS = {}
        for _, r in ipairs(today) do ns.RUNS[#ns.RUNS + 1] = r end
        for _, r in ipairs(RUNS) do ns.RUNS[#ns.RUNS + 1] = r end
        ns.TODAY = { stamp = stamp, start = "today-fun" }
    end
    assert(loadfile(dir .. "/Tour.lua"))("Wayfinder", ns)
    assert(loadfile(dir .. "/Wayfinder.lua"))("Wayfinder", ns)
    eventsFrame.scripts.OnEvent(eventsFrame, "ADDON_LOADED", "Wayfinder")
end
local function Tick(dt) now = now + (dt or 0.1); wf.scripts.OnUpdate(wf, 1) end
local function Fire(e, ...) eventsFrame.scripts.OnEvent(eventsFrame, e, ...) end
local function Slash(s) SlashCmdList.WAYFINDER(s) end
local function Title() return fonts[1].text end
local function Arrow() return textures[2].rgb end
local function Near(rgb, c) return rgb and math.abs(rgb[1] - c[1]) < 1e-6 and math.abs(rgb[2] - c[2]) < 1e-6 and math.abs(rgb[3] - c[3]) < 1e-6 end
local function List()
    chat = {}
    Slash("list")
    local out = {}
    for _, m in ipairs(chat) do out[#out + 1] = m:match("%d+%. (.-) %- ") end
    return out
end
local HERB, ORE = { 0.45, 0.85, 0.35 }, { 0.85, 0.5, 0.25 }

-- The toggle and its saving -----------------------------------------------------------------------------------

WayfinderDB = nil
Load()
local db = WayfinderDB
Tick()
check(db.mode == nil and Title() == "A trainer", "a new character starts on its runs")
Slash("mode")
check(db.mode == "quest" and db.modeBy["Chalice-Forever"] == "quest", "/wf mode: Quest mode, saved for this character")
Slash("mode")
check(db.mode == "gather" and db.modeBy["Chalice-Forever"] == "gather", "/wf mode again: Gather mode")
Slash("mode quest"); check(db.mode == "quest", "/wf mode quest chooses it")
Slash("mode off"); check(db.mode == nil and db.modeBy["Chalice-Forever"] == nil, "/wf mode off: back to the runs")
Tick(); check(Title() == "A trainer", "and the run is where it was")
Slash("mode gather")
me = "Zulcalice"; Load()
check(WayfinderDB.mode == nil, "another character keeps its own mode (none)")
me = "Chalice"; Load()
check(WayfinderDB.mode == "gather", "and this one's Gather mode survives a reload")

-- the run name's menu offers both modes, and picking a run leaves the mode
buttons[3].scripts.OnClick(buttons[3])
local quest, run
for _, e in ipairs(menu) do
    if e.label:match("^Quest mode") then quest = e end
    if e.label:match("^Trainers") then run = e end
end
check(quest and run, "the run menu lists Quest mode and the runs")
quest.pick(); check(WayfinderDB.mode == "quest", "picking Quest mode in the menu switches to it")
run.pick(); check(WayfinderDB.mode == nil and WayfinderDB.active == "trainers", "picking a run goes back to the runs")

-- the mode button beside Next: its label is the mode; left-click alternates Quest and Gather, right-click the runs
local modeB
for _, b in ipairs(buttons) do if b.text == "Modes" then modeB = b end end
check(modeB, "a Modes button while you follow a run")
modeB.scripts.OnClick(modeB, "LeftButton")
check(WayfinderDB.mode == "quest" and modeB.text == "Quest", "left-click: Quest mode, and the button says so")
modeB.scripts.OnClick(modeB, "LeftButton")
check(WayfinderDB.mode == "gather" and modeB.text == "Gather", "left-click again: Gather mode")
modeB.scripts.OnClick(modeB, "RightButton")
check(WayfinderDB.mode == nil and modeB.text == "Modes", "right-click: back to your runs")

-- Gather mode: the zone's nodes, tinted by the next one ---------------------------------------------------------

db = WayfinderDB
Slash("mode gather"); Tick()
local list = List()
check(#list == 4, "four Darkshore nodes: no mailbox, no other zone, no lumber, one copper for two runs")
check(list[1] == "Peacebloom, Darkshore" and list[2] == "Copper Vein, Darkshore", "nearest first from where you stand")
check(Near(Arrow(), HERB), "the wisp is leaf green while a herb is next")
player.x = 0.35; Tick(); Tick()  -- one tick moves on, the next shows it
check(Title() == "Copper Vein, Darkshore", "passing the herb moves on to the vein")
check(Near(Arrow(), ORE), "and the wisp turns copper for ore")
player.x = 0.45; Tick(); Tick()
check(Near(Arrow(), HERB), "Silverleaf next: green again")
player.x = 0.55; Tick(); Tick(); player.x = 0.65; Tick(); Tick()
check(Title() == "Odd find, Darkshore" or Title() == "Peacebloom, Darkshore", "it keeps moving on")
local odd = false
for _, t in ipairs(list) do if t == "Odd find, Darkshore" then odd = true end end
check(odd, "a node in a Mine run that says it's a herb is kept, by its own kind")

-- only the professions this character has, where the game says
C_SkillInfo = { GetSkillLineInfoByID = function(id) if id == 182 then return { skillID = 182, rank = 50 } end end }
player.x = 0.25
Slash("mode gather"); Tick()
list = List()
local ore = false
for _, t in ipairs(list) do if t:match("Vein") then ore = true end end
check(#list == 3 and not ore, "a herbalist without mining gets no veins")
C_SkillInfo = nil

Slash("mode off"); Tick()
check(not Near(Arrow(), HERB) and not Near(Arrow(), ORE) and Near(Arrow(), { 0.45, 1, 0.85 }),
    "off Gather mode the wisp has its own blue-green back")

-- Quest mode: the quest log's places on this continent ---------------------------------------------------------

local LOG = {
    { title = "Darkshore", isHeader = true },
    { questID = 101, title = "Bears" },
    { questID = 102, title = "Crabs" },
    { questID = 103, title = "Letter" },
    { questID = 104, title = "Far away" },
}
local POIS = {
    [1439] = { { questID = 101, x = 0.60, y = 0.40 }, { questID = 102, x = 0.26, y = 0.41 },
               { questID = 999, x = 0.25, y = 0.40 }, { questID = 103, x = 0.24, y = 0.40, isQuestStart = true } },
}
C_QuestLog = {
    GetNumQuestLogEntries = function() return #LOG, #LOG - 1 end,
    GetInfo = function(i) return LOG[i] end,
    GetQuestsOnMap = function(m) return POIS[m] or {} end,
    GetNextWaypoint = function(id)
        if id == 103 then return 1439, 0.30, 0.40 end
        if id == 104 then return 1453, 0.50, 0.50 end
    end,
    ReadyForTurnIn = function(id) return id == 102 end,
}
player.x, player.y = 0.25, 0.40
Slash("mode quest"); Tick()
list = List()
check(#list == 3, "three quests here: not the one on another continent, not one you don't have")
check(list[1] == "Turn in: Crabs" and list[2] == "Letter" and list[3] == "Bears",
    "nearest first, a finished quest as a turn-in, a quest with no pin by its next waypoint")
check(Title() == "Turn in: Crabs", "the arrow points to the nearest")
Tick(0.5)  -- you're within 20 yards of the crabs: reached on the last tick
check(Title() == "Turn in: Crabs", "reaching a stop waits for the rebuild gap")
Tick(2.5)
check(Title() == "Letter", "then it's dropped and the walk worked out again from here")
-- the quest log changes: a quest close by joins, after the gap
table.insert(LOG, { questID = 105, title = "Nearby" })
POIS[1439][#POIS[1439] + 1] = { questID = 105, x = 0.27, y = 0.40 }
Fire("QUEST_LOG_UPDATE"); Tick(0.1)
check(Title() == "Letter", "a quest log change waits for the gap")
Tick(2.5)
check(Title() == "Nearby", "then the new quest is on the walk, nearest first")
Slash("next"); check(List()[1] == "Letter", "Next drops the stop and works the walk out again")

-- A nodes-only list: Gather mode tours its spots (the 60 nearest), the run menu never offers it ----------------

local many = {}
for i = 1, 80 do many[i] = { id = "n" .. i, map = 1439, x = 20 + (i % 10) * 6, y = 20 + math.floor(i / 10) * 6, title = "Peacebloom" } end
RUNS[#RUNS + 1] = { id = "nodes-1439", name = "Nodes: map 1439", mode = "gather", nodes = true, steps = many }
player.x = 0.25
Slash("mode gather"); Tick(); Tick(3)
local tour = List()
check(#tour == 60, "80 known spots: the 60 nearest make the tour (" .. #tour .. ")")
buttons[3].scripts.OnClick(buttons[3])
local offered = false
for _, e in ipairs(menu) do if e.label:match("^Nodes") then offered = true end end
check(not offered, "the nodes-only list isn't offered as a run")
table.remove(RUNS)
Slash("mode off")

-- Missing APIs and secret values ---------------------------------------------------------------------------------

C_QuestLog = nil
Slash("mode quest"); Tick()
check(Title() == "No quests with a place on this continent", "no quest API: an empty walk, no error")
C_QuestLog = { GetNumQuestLogEntries = function() return 1 end, GetInfo = function() return { questID = SECRET, title = SECRET } end }
function issecretvalue(v) return v == SECRET end
Slash("mode quest"); Tick()
check(Title() == "No quests with a place on this continent", "a secret quest ID is skipped")
C_QuestLog = { GetNumQuestLogEntries = function() error("not in combat") end }
Slash("mode quest"); Tick()
check(Title() == "No quests with a place on this continent", "an API that throws is caught")
player.x = SECRET
Slash("mode gather"); Tick(); Tick(3)
check(Title() == "Working out the route", "a secret position: Gather mode waits for one")
player.x = 0.25; Tick(3)
check(Title() == "Peacebloom, Darkshore", "and builds once the position can be read")
C_Map.GetMapChildrenInfo, C_Map.GetMapInfo = nil, nil
Slash("mode quest"); Tick()
check(true, "no map hierarchy API: no error")
-- folding, three levels: everything, then the arrow and title, then only the guide (the wisp for a night elf,
-- the bone for an orc); the fold button and /wf fold go one level down, and clicking the guide opens it out again
local fold
for _, b in ipairs(buttons) do if b.text == "-" then fold = b end end
check(fold, "a fold button, showing -")
local bone
for _, t in ipairs(textures) do if (t.tex or ""):find("tusk$") then bone = t end end
check(bone and not bone.shown, "a bone texture, hidden at first")
function wf:SetSize(w, h) self.w, self.h = w, h end
local folded = {}
for _, b in ipairs(buttons) do if b ~= fold and b.text and b.text ~= "" then folded[#folded + 1] = b end end
local function AllHidden() local h = true; for _, b in ipairs(folded) do h = h and not b.shown end; return h end
fold.scripts.OnClick(fold)
check(fold.text == "o" and wf.h == 84 + 24 and fonts[1].shown, "folded once: a short frame, the title still shown")
check(AllHidden() and not fonts[2].shown and not fonts[3].shown, "folded once: the buttons and the lines under the title are hidden")
fold.scripts.OnClick(fold); Tick()
check(wf.w == 84 and wf.h == 84 and not fonts[1].shown and not fold.shown, "folded twice: only the guide, no title, no fold button")
check((textures[2].tex or ""):find("wisp$") and not bone.shown, "a night elf folded twice: the wisp, not the bone")
check(WayfinderDB.foldBy[me .. "-Forever"] == 2, "the fold level is kept for this character")
wf.scripts.OnMouseDown(wf); wf.scripts.OnMouseUp(wf, "LeftButton")
check(WayfinderDB.fold == nil and wf.w == 250 and fold.shown and fold.text == "-" and fonts[2].shown and folded[1].shown,
    "clicking the guide opens everything out again")
-- race picks the guide at every fold level: a night elf's wisp and an orc's bone at 0, 1 and 2
check((textures[2].tex or ""):find("wisp$") and not bone.shown, "a night elf, everything shown: the wisp, not the bone")
function UnitRace() return "Orc", "Orc" end
Slash("wisp"); Slash("wisp")  -- back to the race's own choice (the first /wf wisp sets it explicitly)
WayfinderDB.wisp = nil
Tick()
check(not bone.shown and (textures[2].tex or ""):find("arrow$"), "an orc, everything shown: the arrow (no orc guide for now)")
Slash("fold"); Tick()
check(not bone.shown and (textures[2].tex or ""):find("arrow$") and fonts[1].shown, "an orc folded once: the arrow and the title")
Slash("fold"); Tick()
check(not bone.shown and (textures[2].tex or ""):find("arrow$") and textures[2].shown, "an orc folded twice: only the arrow, and it stays shown so there is something to click")
Slash("fold")
check(WayfinderDB.fold == nil and folded[1].shown, "/wf fold a third time: everything again")
-- class tints the guide now and then: over a minute, mostly its own white, sometimes leaning to the class colour
local function Sweep(get)
    local white, leaning, max = 0, 0, 0
    for _ = 1, 60 do
        Tick(1)
        local c = get()
        if c and Near(c, { 1, 1, 1 }) then white = white + 1 elseif c then leaning = leaning + 1 end
        if c then max = math.max(max, 1 - math.min(c[1], c[2], c[3])) end
    end
    return white, leaning, max
end
function UnitClass() return "Mage", "MAGE" end
RAID_CLASS_COLORS.MAGE = { r = 0.25, g = 0.78, b = 0.92 }
-- (an orc's own guide is off for now, so an orc mage follows the class-coloured arrow, which doesn't drift)
function UnitRace() return "Night Elf", "NightElf" end
function UnitClass() return "Druid", "DRUID" end
Slash("wisp"); Slash("wisp"); WayfinderDB.wisp = nil
local teal = true
local function WispColour() local c = Arrow(); if not Near(c, { 0.45, 1, 0.85 }) then teal = false end; return c end
Sweep(WispColour)
check(teal, "a night elf's wisp keeps its own blue-green all the time, never drifting to the class colour")

issecretvalue = nil
-- today's runs: a new day's route is switched to once, out of Quest mode, from its first step; the same day's
-- route leaves your own choice alone after a /reload
local TODAY = {
    { id = "today-fun", name = "Today: fun", today = true, steps = {
        { id = "f1", map = 1439, x = 40, y = 40, title = "Fun one" }, { id = "f2", map = 1439, x = 60, y = 40, title = "Fun two" } } },
    { id = "today-vendor", name = "Today: vendor to AH", today = true, steps = {
        { id = "v1", map = 1457, x = 48.5, y = 21.5, title = "Fyldan" } } },
}
Slash("mode quest")
chat = {}
Load(TODAY, "day1")
db = WayfinderDB
check(db.active == "today-fun" and db.mode == nil, "a new day's route: switched to the fun run, out of Quest mode")
local said = false
for _, m in ipairs(chat) do said = said or (m:find("Today's routes are ready: Today: fun", 1, true) ~= nil) end
check(said, "and says so in chat")
db.at["today-fun"] = "f2"
db.active, db.activeBy[me] = "trainers", "trainers"
Load(TODAY, "day1")
check(WayfinderDB.active == "trainers" and WayfinderDB.at["today-fun"] == "f2", "the same day's route: your choice and progress kept")
Load(TODAY, "day2")
check(WayfinderDB.active == "today-fun" and WayfinderDB.at["today-fun"] == nil, "the next day's route: switched again, from the start")
-- the mode button goes round Quest, Gather, Fun and Vendor; Fun and Vendor pick today's runs
Tick()
local funB
for _, b in ipairs(buttons) do if b.text == "Fun" then funB = b end end
check(funB, "on the fun run the mode button says Fun")
funB.scripts.OnClick(funB, "LeftButton")
check(WayfinderDB.active == "today-vendor" and WayfinderDB.mode == nil and funB.text == "Vendor", "left-click: Vendor")
funB.scripts.OnClick(funB, "LeftButton")
check(WayfinderDB.mode == "quest" and funB.text == "Quest", "left-click again: round to Quest")
Slash("mode fun")
check(WayfinderDB.active == "today-fun" and WayfinderDB.mode == nil and funB.text == "Fun", "/wf mode fun picks the fun run")
Load()
Tick()
check(WayfinderDB.active == "trainers" and Title() == "A trainer", "no Today.lua: back to the runs there are")
chat = {}
Slash("mode vendor")
check(WayfinderDB.active == "trainers" and chat[1] and chat[1]:find("No vendor run yet", 1, true),
    "no today runs: /wf mode vendor says so and stays put")
C_Map.GetMapInfo = C_Map.GetMapInfo or function() end  -- taken away by the missing-API checks above
Slash("mode gather"); Slash("mode")
check(WayfinderDB.mode == "quest", "no today runs: the toggle goes from Gather back round to Quest")
Slash("mode off")
-- a today run's quest step with no coordinates is found live from the game's quest pin, or its next waypoint
local QTODAY = { { id = "today-fun", name = "Today: fun", today = true, steps = {
    { id = "q777", map = 1439, title = "A quest with no place" }, { id = "q778", map = 1439, title = "Waypoint only" } } } }
local realQ = C_QuestLog
C_QuestLog = setmetatable({
    GetQuestsOnMap = function(m) if m == 1439 then return { { questID = 777, x = 0.42, y = 0.37 } } end return {} end,
    GetNextWaypoint = function(id) if id == 778 then return 1439, 0.5, 0.25 end end,
}, { __index = realQ })
Load(QTODAY, "day3")
chat = {}
Slash("list")
check(chat[1] and chat[1]:find("42.0, 37.0", 1, true), "a quest step with no place points at its quest pin: " .. tostring(chat[1]))
check(chat[2] and chat[2]:find("50.0, 25.0", 1, true), "or at the game's next waypoint: " .. tostring(chat[2]))
-- a quest step the game can't place says whether the quest is in your log, never the trainer text
local NOPLACE = { { id = "today-fun", name = "Today: fun", today = true, steps = {
    { id = "q779", map = 1439, title = "Dropped" }, { id = "q780", map = 1439, title = "Held, no pin" } } } }
C_QuestLog = setmetatable({ GetQuestsOnMap = function() return {} end, GetNextWaypoint = function() end,
    GetLogIndexForQuestID = function(id) if id == 780 then return 4 end end }, { __index = realQ })
Load(NOPLACE, "day4")
Tick()
check(fonts[3].text and fonts[3].text:find("Not in your quest log", 1, true), "a dropped quest says so: " .. tostring(fonts[3].text))
Slash("next"); Tick()
check(fonts[3].text and fonts[3].text:find("once the quest shows", 1, true) and not fonts[3].text:find("trainer", 1, true),
    "a held quest without a pin: go to its zone, no trainer text: " .. tostring(fonts[3].text))
-- a quest stop's title carries its quest's name, once, and only when the game knows it
do
    local was, loads = C_QuestLog, 0
    local NAMES = { [701] = "The Perfect Stout", [702] = "Frosthowl" }
    C_QuestLog = setmetatable({ GetTitleForQuestID = function(id) return NAMES[id] end,
        RequestLoadQuestByID = function() loads = loads + 1 end }, { __index = was })
    check(ns.QuestWords({ id = "b1", title = "6 shimmerweed", turnin = 701 }):find("- The Perfect Stout", 1, true),
        "the quest's name follows the title")
    check(ns.QuestWords({ id = "q702", title = "Frosthowl, Grizzled Den" }) == "", "not when the title names it already")
    check(ns.QuestWords({ id = "end", title = "Trainer" }) == "", "nothing for a stop without a quest")
    check(ns.QuestWords({ id = "t", title = "Giver", quest = 703 }) == "" and ns.QuestWords({ id = "t", title = "Giver", quest = 703 }) == ""
        and loads == 1, "an unknown name is asked for once: " .. loads)
    local ready, handed = {}, {}
    C_QuestLog = setmetatable({ GetTitleForQuestID = function(id) return NAMES[id] end,
        ReadyForTurnIn = function(id) return ready[id] or false end,
        IsQuestFlaggedCompleted = function(id) return handed[id] or false end }, { __index = was })
    local stop = { id = "b1", title = "6 shimmerweed", turnin = 701 }
    check(not ns.QuestWords(stop):find("33ff33", 1, true), "a quest with work left isn't marked")
    local held = C_QuestLog.GetLogIndexForQuestID
    C_QuestLog.GetLogIndexForQuestID = function() end
    check(ns.QuestWords(stop):find("not in your log", 1, true), "a quest you never took says so")
    NOPLACE[1].steps[2].takes = { 700, 701 }
    check(ns.GiverStop(701) == 2 and not ns.GiverStop(999), "finds the stop that gives a quest")
    check(ns.QuestWords(stop):find("(not picked up yet: stop 2)", 1, true), "and the label names it: " .. ns.QuestWords(stop))
    NOPLACE[1].steps[2].takes = nil
    check(not ns.QuestWords({ id = "t", title = "Giver", quest = 701 }):find("not in your log", 1, true), "but not at a stop to take it")
    C_QuestLog.GetLogIndexForQuestID = function() return 1 end
    check(not ns.QuestWords(stop):find("not in your log", 1, true), "nor once it's in your log")
    C_QuestLog.GetLogIndexForQuestID = held
    ready[701] = true
    local words = ns.QuestWords(stop)
    check(words:find("33ff33- The Perfect Stout", 1, true) and words:find("ReadyCheck", 1, true) and words:find("done|r", 1, true),
        "a finished quest turns green with a tick and a word: " .. words)
    handed[701] = true
    check(ns.QuestWords(stop):find("handed in", 1, true), "a quest handed in says so")
    handed[702] = true
    check(ns.QuestWords({ id = "q702", title = "Frosthowl, Grizzled Den" }):find("handed in", 1, true), "marked even when the title names it")
    C_QuestLog = was
end
-- quest stops tick themselves off: handed in, or (collect) objectives done; Back can still visit them
local DONE, FULL = {}, {}
C_QuestLog = setmetatable({ GetQuestsOnMap = function() return {} end, GetNextWaypoint = function() end,
    GetLogIndexForQuestID = function(id) return not DONE[id] and 1 or nil end,
    IsQuestFlaggedCompleted = function(id) return DONE[id] or false end,
    IsComplete = function(id) return FULL[id] or false end }, { __index = realQ })
Load({ { id = "today-fun", name = "Today: fun", today = true, steps = {
    { id = "q781", map = 1439, title = "Report" }, { id = "q782", map = 1439, title = "Crate", collect = true },
    { id = "x-giver", map = 1439, title = "Giver", turnin = 782, hint = "there" },
    { id = "q783", map = 1439, title = "Pick" }, { id = "x-end", map = 1439, title = "End", hint = "there" } } } }, "day4b")
Fire("QUEST_LOG_UPDATE"); Tick()
check(Title() == "Report", "nothing done: it stays: " .. tostring(Title()))
Fire("QUEST_TURNED_IN", 999); Tick()
check(Title() == "Report", "another quest's hand-in moves nothing")
Fire("QUEST_TURNED_IN", 781); Tick()
check(Title() == "Crate", "handed in: on to the next, before the game's own record catches up: " .. tostring(Title()))
DONE[781] = true
Slash("back"); Fire("QUEST_LOG_UPDATE"); Tick()
check(Title():find("^Report") and Title():find("handed in", 1, true) and fonts[3].text:find("Handed in", 1, true), "Back shows it as handed in: " .. tostring(fonts[3].text))
Slash("next"); FULL[782] = true; Fire("QUEST_LOG_UPDATE"); Tick()
check(Title():find("^Giver") and Title():find("done|r", 1, true), "objectives done: on to the giver: " .. tostring(Title()))
FULL[783] = true; Fire("QUEST_TURNED_IN", 782); Tick()
check(Title():find("^Pick"), "the giver's stop goes with its quest; one not marked collect waits for its hand-in: " .. tostring(Title()))
-- a stop that gives quests is over once they're all in the log; a hand-in that gives the next waits for that one too
local HELD, HANDED = {}, {}
C_QuestLog = setmetatable({ GetQuestsOnMap = function() return {} end, GetNextWaypoint = function() end,
    GetLogIndexForQuestID = function(id) return HELD[id] end, IsComplete = function() return false end,
    IsQuestFlaggedCompleted = function(id) return HANDED[id] or false end }, { __index = realQ })
Load({ { id = "today-fun", name = "Today: fun", today = true, steps = {
    { id = "t1", map = 1439, x = 30, y = 40, title = "Two to take", quest = 791, takes = { 791, 792 } },
    { id = "h1", map = 1439, x = 31, y = 40, title = "Hand one in", turnin = 791, takes = 793 },
    { id = "t2", map = 1439, x = 32, y = 40, title = "Had already", quest = 794, takes = 794 },
    { id = "e1", map = 1439, x = 33, y = 40, title = "End" } } } }, "day4c")
HELD[791] = 1; Fire("QUEST_LOG_UPDATE"); Tick()
check(Title():find("^Two to take"), "one of two taken: it stays: " .. tostring(Title()))
HELD[792] = 2; Fire("QUEST_LOG_UPDATE"); Tick()
check(Title():find("^Hand one in"), "both taken: on to the next: " .. tostring(Title()))
HANDED[791], HELD[791] = true, nil; Fire("QUEST_TURNED_IN", 791); Tick()
check(Title():find("^Hand one in"), "handed in, the follow-up not taken yet: it stays: " .. tostring(Title()))
HANDED[794], HELD[793] = true, 1; Fire("QUEST_LOG_UPDATE"); Tick()
check(Title():find("^End"), "follow-up taken: on, and past a stop whose quest was done before: " .. tostring(Title()))
C_QuestLog = realQ
-- a hand-in passed by and ready is named while it's close
do
    local full = { [795] = true }
    C_QuestLog = setmetatable({ GetQuestsOnMap = function() return {} end, GetNextWaypoint = function() end,
        GetLogIndexForQuestID = function() return 1 end, IsComplete = function(id) return full[id] or false end,
        IsQuestFlaggedCompleted = function() return false end }, { __index = realQ })
    Load({ { id = "today-fun", name = "Today: fun", today = true, steps = {
        { id = "h1", map = 1439, x = 30, y = 40, title = "Byancie", turnin = 795 },
        { id = "h2", map = 1439, x = 30, y = 41, title = "Aldria", turnin = 796 },
        { id = "e1", map = 1439, x = 33, y = 40, title = "End", note = "On" } } } }, "day4d")
    local run = { steps = ns.RUNS[1].steps, id = "today-fun" }
    player.map, player.x, player.y = 1439, 0.29, 0.40
    local s, yards = ns.ReadyBehind(run, { id = "e1" })
    check(s and s.id == "h1" and yards < 100, "the one that's ready, not the one that isn't")
    check(not ns.ReadyBehind(run, { id = "h1" }), "a stop still to come isn't behind")
    player.x = 0.90
    check(not ns.ReadyBehind(run, { id = "e1" }), "and not from across the zone")
    C_QuestLog = realQ
end
-- the map pin comes down near the spot (14 Dec: it hid a quest giver's "?"), and goes back up once you walk off
local wp
C_Map.SetUserWaypoint = function(pt) wp = pt end
C_Map.ClearUserWaypoint = function() wp = nil end
C_SuperTrack = { SetSuperTrackedUserWaypoint = function() end }
UiMapPoint = { CreateFromCoordinates = function(m, x, y) return { m = m, x = x, y = y } end }
Load({ { id = "today-fun", name = "Today: fun", today = true, steps = {
    { id = "pin1", map = 1439, x = 30, y = 40, title = "Spot" } } } }, "day5")
player.map, player.x, player.y = 1439, 0.20, 0.40; Tick()
check(wp and wp.x == 0.30, "100 yd off, the step has its map pin")
player.x = 0.27; Tick()
check(wp == nil, "30 yd off, the pin comes down")
player.x = 0.245; Tick()
check(wp == nil, "55 yd off, it stays down")
player.x = 0.22; Tick()
check(wp and wp.x == 0.30, "80 yd off, it goes back up")
-- the pin's hover names the stop, on the big map and the minimap; your own pin keeps the game's text
do
    local hooks, post, lines = {}, nil, {}
    local oldTip, oldEnum = GameTooltip, Enum
    MAP_PIN_SHARING = "Map Pin"
    WaypointLocationPinMixin = { OnMouseEnter = function() end }
    hooksecurefunc = function(_, name, fn) hooks[name] = fn end
    Enum = setmetatable({ TooltipDataType = { MinimapMouseover = 20 } }, { __index = oldEnum })
    TooltipDataProcessor = { AddTooltipPostCall = function(_, fn) post = fn end }
    GameTooltip = { AddLine = function(_, s) lines[#lines + 1] = s end, Show = noop, NumLines = function() return 2 end }
    local function Line(s) return { text = s, SetText = function(l, v) l.text = v end, GetText = function(l) return l.text end } end
    C_Map.GetUserWaypoint = function() return wp and { uiMapID = wp.m, position = { x = wp.x, y = wp.y } } end
    Load({ { id = "today-fun", name = "Today: fun", today = true, steps = {
        { id = "pin2", map = 1439, x = 30, y = 40, title = "The crate", note = "Prowl in." } } } }, "day5b")
    player.x = 0.20; Tick()
    GameTooltipTextLeft1 = Line("Map Pin")
    hooks.OnMouseEnter()
    check(GameTooltipTextLeft1.text == "The crate" and lines[2] == "Prowl in." and lines[3]:find("stop 1 of 1", 1, true),
        "the big map's pin names its stop")
    GameTooltipTextLeft1, GameTooltipTextLeft2 = Line("Copper Vein"), Line("Map Pin")
    post(GameTooltip)
    check(GameTooltipTextLeft1.text == "Copper Vein" and GameTooltipTextLeft2.text == "The crate", "the minimap's too, only its own line")
    wp = { m = 1439, x = 0.7, y = 0.7 }
    GameTooltipTextLeft1, GameTooltipTextLeft2 = Line("Map Pin"), Line("Peacebloom")
    hooks.OnMouseEnter(); post(GameTooltip)
    check(GameTooltipTextLeft1.text == "Map Pin", "a pin you placed yourself is left alone")
    GameTooltip, Enum, C_Map.GetUserWaypoint, hooksecurefunc = oldTip, oldEnum, nil, nil
    WaypointLocationPinMixin, TooltipDataProcessor = nil, nil
end
C_Map.SetUserWaypoint, C_Map.ClearUserWaypoint, C_SuperTrack, UiMapPoint = nil, nil, nil, nil
-- a trainer's window near a vendor stop leaves it alone (22 Dec: Soolie Berryfizz was "at" the cooking trainer)
local SHOPS = { { id = "today-vendor", name = "Today: vendor to AH", today = true, steps = {
    { id = "v-soolie", map = 1439, x = 30, y = 40, title = "Soolie" },
    { id = "t-cook", map = 1439, x = 30, y = 40, title = "Cook", learn = "Cooking" } } } }
WayfinderDB.vendorFixesCleared = nil
WayfinderDB.fixes["today-vendor"] = { ["v-soolie"] = { map = 1439, x = 5, y = 5 } }
Load(SHOPS, "day6")
WayfinderDB.active, WayfinderDB.mode = "today-vendor", nil
Tick()
check(WayfinderDB.fixes["today-vendor"] == nil, "vendor stops moved by the old bug go back to their own places, once")
player.map, player.x, player.y = 1439, 0.28, 0.40
Fire("TRAINER_SHOW"); Fire("TRAINER_CLOSED"); Tick()
check(Title() == "Soolie" and not (WayfinderDB.fixes["today-vendor"] or {})["v-soolie"],
    "a trainer beside a vendor stop neither moves it nor ticks it off: " .. tostring(Title()))
Slash("next"); Tick()
Fire("TRAINER_SHOW")
check((WayfinderDB.fixes["today-vendor"] or {})["t-cook"], "a real trainer stop still learns where the trainer stands")
WayfinderDB.hidden = true
local went = WayfinderGo(1418, 38.99, 19.73, "The ruins"); Tick()
check(went and Title() == "The ruins" and not WayfinderDB.hidden, "another addon can send a place on another map")
went = WayfinderGo(1455, 77.5, 11.8, "Karnik"); Tick()
check(went and Title() == "Karnik", "  and the next one replaces it")
local sent = 0
for _, s in ipairs(WayfinderDB.custom.steps) do if s.sent then sent = sent + 1 end end
check(sent == 1, "  so they don't pile up")
-- clicking a quest stop's title or note opens that quest (28 Dec, Luke)
do
    local oldQ, oldTip, opened, fighting, moved = C_QuestLog, GameTooltip, {}, false, 0
    local log, done, tip = { [696] = 3 }, {}, nil
    C_QuestLog = { GetLogIndexForQuestID = function(id) return log[id] end,
        IsQuestFlaggedCompleted = function(id) return done[id] or false end, IsComplete = function() return false end }
    QuestMapFrame_OpenToQuestDetails = function(id) opened[#opened + 1] = id end
    InCombatLockdown = function() return fighting end
    GameTooltip = { SetOwner = noop, AddLine = function(_, s) tip = s end, Show = noop, Hide = noop }
    buttons = {}
    Load({ { id = "today-fun", name = "Today: fun", today = true, steps = {
        { id = "q696", map = 1439, x = 30, y = 40, title = "Attack on the Tower", note = "Raid the tower." },
        { id = "inn", map = 1439, x = 50, y = 40, title = "The inn" } } } }, "day7")
    WayfinderDB.active, WayfinderDB.mode = "today-fun", nil
    Tick()
    local clicks = {}
    for _, b in ipairs(buttons) do if b.over then clicks[b.over.text or ""] = b end end
    local onTitle, onNote = clicks["Attack on the Tower"], clicks["Raid the tower."]
    check(onTitle and onNote, "the title and the note can both be clicked")
    onTitle.scripts.OnEnter(onTitle); check(tip and tip:find("open this quest"), "  and say so on hover")
    onTitle.scripts.OnClick(onTitle); onNote.scripts.OnClick(onNote)
    check(#opened == 2 and opened[1] == 696 and opened[2] == 696, "  and open that quest")
    wf.StartMoving = function() moved = moved + 1 end
    onTitle.scripts.OnDragStart(onTitle); onTitle.scripts.OnDragStop(onTitle)
    check(moved == 1, "  and still drag Wayfinder")
    fighting = true; onTitle.scripts.OnClick(onTitle); fighting = false
    check(#opened == 2 and chat[#chat]:find("in a fight"), "in a fight it says so instead")
    log[696] = nil; onTitle.scripts.OnClick(onTitle)
    check(#opened == 2 and chat[#chat]:find("isn't in your quest log", 1, true), "a quest you don't have says so")
    done[696] = true; onTitle.scripts.OnClick(onTitle)
    check(#opened == 2 and chat[#chat]:find("handed in", 1, true), "a finished one says so")
    done[696] = nil
    Slash("fold"); check(onTitle.shown and not onNote.shown, "folded once, only the title is clickable")
    Slash("fold"); check(not onTitle.shown, "folded to the guide, neither is in the way")
    Slash("fold"); check(onTitle.shown and onNote.shown, "unfolded, both are back")
    Slash("next"); Tick(); tip = nil
    onTitle.scripts.OnEnter(onTitle); onTitle.scripts.OnClick(onTitle)
    check(#opened == 2 and tip == nil, "a stop that isn't a quest opens nothing")
    C_QuestLog, GameTooltip, QuestMapFrame_OpenToQuestDetails, InCombatLockdown = oldQ, oldTip, nil, nil
end

-- a run made for one character: switched to once, on that character only
do
    local sent = { id = "sent-nina", name = "Nina", char = "Mooncast", once = "s1",
        steps = { { id = "nina", map = 1439, x = 10.7, y = 72.4, title = "Nina Surefire" }, { id = "back", map = 1439, x = 50, y = 50, title = "Back" } } }
    local today = { { id = "today-fun", name = "Fun", char = "Chalice", today = true, steps = { { id = "f", map = 1439, x = 1, y = 1, title = "Fun stop" } } }, sent }
    WayfinderDB = nil
    me = "Chalice"; Load(today, "d1"); Tick()
    check(Title() == "Fun stop", "someone else's place doesn't move this character")
    me = "Mooncast"; Load(today, "d1"); Tick()
    check(Title() == "Nina Surefire", "the character it's for is switched to it: " .. tostring(Title()))
    Slash("next"); Load(today, "d1"); Tick()
    check(Title() == "Back", "once only: a reload keeps the place reached")
    me = "Chalice"; Load(today, "d1"); Tick()
    check(Title() == "Fun stop" and WayfinderDB.onceBy.Chalice == nil, "and the other character is where it was")
end

-- the way on foot as dots: the right side of the minimap, the right place on the big map, and gone when there's none
do
    local oldMap, oldPath, oldFrame, oldWorld = Minimap, ns.Path, CreateFrame, WorldMapFrame
    local function Put(f)
        function f:SetPoint(_, to, _, x, y) self.at = { to, x, y } end
        function f:SetSize(w) self.wide = w end
        function f:SetFrameLevel(l) self.level = l end
        function f:GetFrameLevel() return self.level or 1 end
        return f
    end
    function CreateFrame(kind, name, parent)
        local f = Put(oldFrame(kind, name, parent))
        function f:GetParent() return parent end
        return f
    end
    Minimap = Region({ GetZoom = function() return 0 end, GetWidth = function() return 200 end, GetFrameLevel = function() return 1 end })
    WorldMapFrame = Region({ GetMapID = function() return 1439 end, GetCanvasScale = function() return 1 end,
        GetCanvas = function() return Region({ GetSize = function() return 1000, 500 end }) end })
    player.map, player.x, player.y = 1439, 0.25, 0.40   -- world -400 north, -250 west
    ns.Path = { Trail = function() return { { -300, -250 }, { -400, -350 }, { -400, -750 } } end }
    local up, whole = -5, -37
    ns.Path.Rise = function() return up, whole end
    check(ns.RiseWords("inside") == ", go down: it's 37 yd below you", "says which way the ramp goes: " .. ns.RiseWords("inside"))
    up, whole = 3, 2
    check(ns.RiseWords("out") == ", go up" and ns.RiseWords("there") == "", "nothing about a few yards, or on open ground")
    ns.trailAt = GetTime(); ns.trail.Draw()
    local small, big = ns.trail.small, ns.trail.big
    check(small[1].at[2] == 0 and small[1].at[3] > 40 and small[1].at[3] < 45, "100 yards north is up on the minimap: " .. small[1].at[3])
    check(small[2].at[2] > 40 and math.abs(small[2].at[3]) < 0.01, "100 yards east is to the right: " .. small[2].at[2])
    check(not small[3], "a place past the minimap's edge isn't drawn on it")
    check(math.abs(big[3].at[2] - 750) < 0.01 and math.abs(big[3].at[3] + 200) < 0.01, "on the big map at 75, 40: " .. big[3].at[2])
    local first, last = big[1][2].rgb, big[3][2].rgb
    check(first[1] == 1 and first[2] > 0.9 and last[3] > 0.8 and last[2] < 0.5, "yellow first, violet last")
    check(big[1].wide > big[2].wide and big[2].wide > big[3].wide, "and each smaller than the one before")
    check(big[1].level > big[3].level, "the sooner on top where they cross")
    local plain = small[1].wide
    ns.Path.Trail = function() return { { -380, -250, 100 }, { -370, -250, 97 }, { -360, -250, 92 }, { -350, -250, 99 } } end
    ns.Path.Floor = function() return 100 end
    ns.trail.Draw()
    check(small[1].wide == plain and small[3].wide < small[4].wide, "a dot on the floor below is smaller than one further on, on yours")
    ns.Path.Floor = nil
    ns.trailAt = 0; ns.trail.Draw()
    check(not small[1].shown and not big[3].shown, "no way in hand: no dots")
    Minimap, ns.Path, CreateFrame, WorldMapFrame = oldMap, oldPath, oldFrame, oldWorld
end
return ok
