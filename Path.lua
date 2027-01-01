-- Path: a way on foot from you to a step, round whatever is too steep to climb (1 Jan 2027: Luke, "it pointed me to a
-- large mountain I can't climb").
--
-- The search is A* (Hart, Nilsson & Raphael, 1968) on a grid of 4.17-yard cells from Land.lua, which
-- tools/terrain/build_land.py writes from the game's own map files: 0 blocked, 1 open, 2 water, 3 a cave mouth, 4 open
-- beside something blocked. Steps go to the eight cells round a cell and never cut a blocked corner. Water and edges
-- cost more than open ground (a swimmer moves at about two thirds of a run). The estimate is the plain distance times
-- 1.05, so a way is at most 5% longer than the best one. A search runs a slice at a time, so no frame waits for it.
--
-- The guide then points at the furthest place along the way that you can walk straight to. Somewhere under a hill is
-- reached by its nearest cave mouth; once you're there, or indoors, or where there's no map, it points straight.
--
-- World x grows north and y grows west, in yards, as C_Map.GetWorldPosFromMapPos gives them.

local _, ns = ...
local Path = {}
ns.Path = Path

local N, SIDE = 128, 64 * 128
local CELL = 1600 / 3 / N
local COST = { 1, 1.5, nil, 1.6 }
local SLICE = 1500       -- cells looked at per tick
local MOST = 400000      -- cells before giving up
local LOOK = 60          -- yards ahead to point, where the way is clear
local STRAY = 30         -- yards off the way before it's worked out again
local AGAIN = 3          -- seconds between two searches for the same step
local CAVE = 300         -- yards from a place under a hill to look for its cave mouth
local DIAGONAL = math.sqrt(2)

-- Places the game moves you between by itself: { continent, x, y, x, y }, both ways
local LINKS = {
    { 1, 9946, 2618, 8794, 965 },   -- the portal: Darnassus and Rut'theran Village
}

local plain, which = {}, {}      -- each tile's cells, and its countries, as strings of one byte a cell
local code                       -- letter to value and length

--- A tile's packed runs as one string, a byte a cell.
local function Unpack(packed)
    if not code then
        code = {}
        for k, length in ipairs(WayfinderLand.lengths) do
            for v = 0, 4 do
                local c = v + 5 * (k - 1)
                code[35 + c + (c >= 57 and 1 or 0)] = string.char(v):rep(length)
            end
        end
    end
    local out = {}
    for i = 1, #packed do out[i] = code[packed:byte(i)] end
    return table.concat(out)
end

--- The land's entry for a cell's tile, its key, and the cell's place in the tile.
local function Tile(cont, r, c)
    local tiles = WayfinderLand.continents[cont]
    if not tiles or r < 0 or c < 0 or r >= SIDE or c >= SIDE then return end
    local number = math.floor(r / N) * 64 + math.floor(c / N)
    return tiles[number], cont * 4096 + number, (r % N) * N + c % N + 1
end

--- What a cell is, 0 to 4; 0 where there's no map.
local function Kind(cont, r, c)
    local tile, key, at = Tile(cont, r, c)
    if not tile then return 0 end
    local s = plain[key]
    if not s then s = Unpack(tile[1]) plain[key] = s end
    return s:byte(at)
end

local function Open(cont, r, c)
    local k = Kind(cont, r, c)
    return k ~= 0 and k ~= 3
end

--- The country a cell is in: cells with the same one can be walked between. Nil for a blocked cell.
local function Country(cont, r, c)
    if not Open(cont, r, c) then return end
    local tile, key, at = Tile(cont, r, c)
    if not tile[3] then return tile[2][1] end
    local s = which[key]
    if not s then s = Unpack(tile[3]) which[key] = s end
    return tile[2][s:byte(at)]
end

local function Cell(x, y) return math.floor((32 * N) - x / CELL), math.floor((32 * N) - y / CELL) end
local function Middle(r, c) return (32 * N - r - 0.5) * CELL, (32 * N - c - 0.5) * CELL end

--- The nearest cell within reach cells that test(r, c) accepts.
local function Near(r, c, reach, test)
    if test(r, c) then return r, c end
    local br, bc, best
    for dr = -reach, reach do
        for dc = -reach, reach do
            local d = dr * dr + dc * dc
            if d <= reach * reach and (not best or d < best) and test(r + dr, c + dc) then br, bc, best = r + dr, c + dc, d end
        end
    end
    return br, bc
end

--- Whether you can walk straight from a world place to a cell, without a swim the way itself doesn't take.
local function Clear(cont, px, py, r2, c2)
    local r, c = 32 * N - px / CELL, 32 * N - py / CELL
    local pr, pc = math.floor(r), math.floor(c)
    local wet = Kind(cont, pr, pc) == 2 or Kind(cont, r2, c2) == 2
    local dr, dc = r2 + 0.5 - r, c2 + 0.5 - c
    local steps = math.ceil(math.max(math.abs(dr), math.abs(dc)) * 5)
    for i = 1, steps do
        local nr, nc = math.floor(r + dr * i / steps), math.floor(c + dc * i / steps)
        if nr ~= pr or nc ~= pc then
            local k = Kind(cont, nr, nc)
            if k == 0 or k == 3 or (k == 2 and not wet) then return false end
            if nr ~= pr and nc ~= pc and not (Open(cont, pr, nc) and Open(cont, nr, pc)) then return false end
            pr, pc = nr, nc
        end
    end
    return true
end
Path.Kind, Path.Country, Path.Cell, Path.Middle, Path.Clear = Kind, Country, Cell, Middle, Clear

--- Where on foot to aim for, to get from one place to another.
-- Returns:
--   start row and column, goal row and column, and "there", "cave", "link" or "near"; or nothing when there's no telling.
local function Aim(cont, px, py, tx, ty)
    local pr, pc = Cell(px, py)
    local r, c = Near(pr, pc, 4, function(a, b) return Open(cont, a, b) end)
    if not r then return end
    local home = Country(cont, r, c)
    local function Mine(a, b) return Country(cont, a, b) == home end
    local tr, tc = Cell(tx, ty)
    local gr, gc = Near(tr, tc, 3, Mine)
    if gr then return r, c, gr, gc, "there" end
    local ar, ac = Near(tr, tc, 3, function(a, b) return Open(cont, a, b) end)
    local away = ar and Country(cont, ar, ac)
    for _, l in ipairs(away and LINKS or {}) do
        for way = 0, 1 do
            local r1, c1 = Cell(l[2 + 2 * way], l[3 + 2 * way])
            local r2, c2 = Cell(l[4 - 2 * way], l[5 - 2 * way])
            r1, c1 = Near(r1, c1, 12, Mine)
            r2 = Near(r2, c2, 12, function(a, b) return Country(cont, a, b) == away end)
            if l[1] == cont and r1 and r2 then return r, c, r1, c1, "link" end
        end
    end
    local mr, mc = Near(tr, tc, math.floor(CAVE / CELL), function(a, b)
        return Kind(cont, a, b) == 3 and Near(a, b, 3, Mine) ~= nil
    end)
    if mr then
        gr, gc = Near(mr, mc, 3, Mine)
        return r, c, gr, gc, "cave"
    end
    gr, gc = Near(tr, tc, 20, Mine)
    if gr then return r, c, gr, gc, "near" end
end

--- A* from one cell to another, as a coroutine that rests every SLICE cells.
-- Returns:
--   the way as a list of { r, c }, or nothing.
local function Search(cont, r, c, gr, gc)
    local start, goal = r * SIDE + c, gr * SIDE + gc
    local cost, from, done = { [start] = 0 }, {}, {}
    local heap, rank, size = { start }, { 0 }, 1
    local looked = 0
    local function Guess(a, b)
        local dr, dc = math.abs(a - gr), math.abs(b - gc)
        return 1.05 * (math.max(dr, dc) + (DIAGONAL - 1) * math.min(dr, dc))
    end
    while size > 0 do
        local u = heap[1]
        local last, f = heap[size], rank[size]
        heap[size], rank[size] = nil, nil
        size = size - 1
        if size > 0 then
            local i = 1
            while true do
                local k = 2 * i
                if k > size then break end
                if k < size and rank[k + 1] < rank[k] then k = k + 1 end
                if rank[k] >= f then break end
                heap[i], rank[i] = heap[k], rank[k]
                i = k
            end
            heap[i], rank[i] = last, f
        end
        if u == goal then
            local way = {}
            while u do
                way[#way + 1] = { math.floor(u / SIDE), u % SIDE }
                u = from[u]
            end
            for i = 1, math.floor(#way / 2) do way[i], way[#way + 1 - i] = way[#way + 1 - i], way[i] end
            return way
        end
        if not done[u] then
            done[u] = true
            looked = looked + 1
            if looked >= MOST then return end
            if looked % SLICE == 0 then coroutine.yield() end
            local ur, uc, base = math.floor(u / SIDE), u % SIDE, cost[u]
            local up, down = COST[Kind(cont, ur - 1, uc)], COST[Kind(cont, ur + 1, uc)]
            local left, right = COST[Kind(cont, ur, uc - 1)], COST[Kind(cont, ur, uc + 1)]
            local function Try(vr, vc, step, length)
                local v = vr * SIDE + vc
                local g = base + step * length
                if not done[v] and (not cost[v] or g < cost[v]) then
                    cost[v], from[v] = g, u
                    size = size + 1
                    local i, h = size, g + Guess(vr, vc)
                    while i > 1 do
                        local k = math.floor(i / 2)
                        if rank[k] <= h then break end
                        heap[i], rank[i] = heap[k], rank[k]
                        i = k
                    end
                    heap[i], rank[i] = v, h
                end
            end
            if up then Try(ur - 1, uc, up, 1) end
            if down then Try(ur + 1, uc, down, 1) end
            if left then Try(ur, uc - 1, left, 1) end
            if right then Try(ur, uc + 1, right, 1) end
            for dr = -1, 1, 2 do
                for dc = -1, 1, 2 do
                    if (dr < 0 and up or dr > 0 and down) and (dc < 0 and left or dc > 0 and right) then
                        local k = COST[Kind(cont, ur + dr, uc + dc)]
                        if k then Try(ur + dr, uc + dc, k, DIAGONAL) end
                    end
                end
            end
        end
    end
end
Path.Search, Path.Aim = Search, Aim

local now = {}  -- the step in hand: { key, cont, tx, ty, state, way, left, at, kind, job, tried }

local function Begin(px, py)
    now.tried, now.job = GetTime(), nil
    local r, c, gr, gc, kind = Aim(now.cont, px, py, now.tx, now.ty)
    if not r then now.state, now.way = "straight", nil return end
    now.kind, now.state = kind, now.way and "ready" or "working"
    now.job = coroutine.create(function() return Search(now.cont, r, c, gr, gc) end)
end

--- Takes the way just found, with the yards left from each place along it.
local function Take(way)
    now.job = nil
    if not way then now.state, now.way = "straight", nil return end
    now.left = { [#way] = 0 }
    for i = #way - 1, 1, -1 do
        local diagonal = way[i][1] ~= way[i + 1][1] and way[i][2] ~= way[i + 1][2]
        now.left[i] = now.left[i + 1] + (diagonal and DIAGONAL or 1) * CELL
    end
    now.way, now.at, now.state = way, 1, "ready"
end

--- Which way to go now, called every tick. All places are world yards on one continent.
-- Args:
--   cont: the continent; px, py: you; tx, ty: the step.
-- Returns:
--   x, y to point at, the yards left on foot, and the kind of way ("there", "cave", "link", "near");
--   or nothing, when straight at it is the best there is.
function Path.Toward(cont, px, py, tx, ty)
    if not WayfinderLand or not WayfinderLand.continents[cont] or Path.off then return end
    if IsIndoors and IsIndoors() then return end
    local key = ("%d:%.0f:%.0f"):format(cont, tx, ty)
    if now.key ~= key then
        now = { key = key, cont = cont, tx = tx, ty = ty }
        Begin(px, py)
    end
    if now.job then
        local ok, way = coroutine.resume(now.job)
        if not ok then now.job, now.state, now.way, Path.lastError = nil, "straight", nil, way
        elseif coroutine.status(now.job) == "dead" then Take(way) end
    end
    if now.state == "straight" then
        if GetTime() - now.tried > 10 * AGAIN then Begin(px, py) end
        return
    end
    if not now.way or now.inside then return end
    local pr, pc = Cell(px, py)
    local way, best, at = now.way, nil, now.at
    for i = math.max(1, now.at - 15), math.min(#way, now.at + 60) do
        local d = (way[i][1] - pr) ^ 2 + (way[i][2] - pc) ^ 2
        if not best or d <= best then best, at = d, i end
    end
    now.at = at
    if math.sqrt(best) * CELL > STRAY and not now.job and GetTime() - now.tried > AGAIN then Begin(px, py) end
    if #way - at <= 4 and math.sqrt(best) * CELL < STRAY then
        now.inside = now.kind == "cave" or now.kind == "near" or nil   -- at the mouth: straight on from here
        if now.kind ~= "link" then return end
    end
    local aim = math.min(#way, at + 1)
    for i = math.min(#way, at + math.floor(LOOK / CELL)), at + 2, -1 do
        if Clear(cont, px, py, way[i][1], way[i][2]) then aim = i break end
    end
    local x, y = Middle(way[aim][1], way[aim][2])
    local rest = now.left[at]
    if now.kind ~= "link" then
        local ex, ey = Middle(way[#way][1], way[#way][2])
        rest = rest + math.sqrt((ex - tx) ^ 2 + (ey - ty) ^ 2)
    end
    return x, y, rest, now.kind
end
