-- Path: a way on foot from you to a step, round whatever is too steep to climb (1 Jan 2027: Luke, "it pointed me to a
-- large mountain I can't climb").
--
-- The search is A* (Hart, Nilsson & Raphael, 1968) on a grid of 4.17-yard cells from Land.lua, which
-- tools/terrain/build_land.py writes from the game's own map files: 0 blocked, 1 open, 2 water, 3 a cave mouth, 4 open
-- beside something blocked. Steps go to the eight cells round a cell and never cut a blocked corner. Water and edges
-- cost more than open ground (a swimmer moves at about two thirds of a run). The estimate is the plain distance times
-- 1.05, so a way is at most 5% longer than the best one. A search runs a slice at a time, so no frame waits for it.
--
-- Caves, mines, dens and cities are nodes about six yards apart, each with its height, joined where you can walk from
-- one to the next (tools/terrain/caves.py). A door joins a node to the ground cell its floor meets, so one search runs
-- over the ground, in at a mouth and along the floor. The game says where you are but not how high, so "indoors" tells
-- the floor of a cave from the hill over it; a step with a cave under it is taken to be in the cave unless it says
-- above = true.
--
-- The guide then points at the furthest place along the way that you can walk straight to, or along a cave's floor a few
-- yards at a time. A hole in the ground with no nodes is led to at its mouth; where there's no map it points straight.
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
local UNDER = 1e8        -- a node's number is this, plus its cave's times ROOM, plus its own; lower is a ground cell
local ROOM = 100000
local LEDGE = 8          -- cells off the walkable ground that a step or you may stand, on a shelf or among rocks
local REACH = 8          -- yards from a step to the nodes that count as being there
local BURIED = { [1455] = true, [1458] = true }   -- Ironforge and the Undercity: cities inside the ground
local STRIDE = 10        -- yards ahead to point in a cave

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

local doors = {}     -- by continent: ground cell to a list of { node number, yards from the cell }
local opened = {}    -- by continent and cave: { r, c, z, deep, beside, out }, worked out when first needed

local function Digits(s, at, count)
    local n = 0
    for i = at, at + count - 1 do
        local b = s:byte(i) - 35
        n = n * 90 + b - (b > 57 and 1 or 0)
    end
    return n
end

--- A cave's nodes: places as rows and columns of the ground's grid (not whole numbers), heights and neighbours.
local function Cave(cont, k)
    local key = cont * 10000 + k
    if opened[key] then return opened[key] end
    local raw = WayfinderLand.caves[cont][k]
    local box, nodes, edges = raw[1], raw[2], raw[3]
    local cave = { r = {}, c = {}, z = {}, deep = {}, beside = {}, out = {}, land = raw[5] }
    for i = 1, #nodes / 6 do
        local at = i * 6 - 5
        local zed = Digits(nodes, at + 4, 2)
        cave.r[i] = 32 * N - (box[1] + Digits(nodes, at, 2) / 4) / CELL - 0.5
        cave.c[i] = 32 * N - (box[2] + Digits(nodes, at + 2, 2) / 4) / CELL - 0.5
        cave.z[i] = box[3] + math.floor(zed / 2) / 4
        cave.deep[i] = zed % 2 == 1
        cave.beside[i] = {}
    end
    local at = 1
    for i = 1, #nodes / 6 do
        local count = Digits(edges, at, 1)
        at = at + 1
        for _ = 1, count do
            local j = Digits(edges, at, 3)
            at = at + 3
            table.insert(cave.beside[i], j)
            table.insert(cave.beside[j], i)
        end
    end
    for d = 1, #raw[4], 7 do
        local i = Digits(raw[4], d, 3)
        cave.out[i] = Digits(raw[4], d + 3, 2) * SIDE + Digits(raw[4], d + 5, 2)
    end
    opened[key] = cave
    return cave
end

--- Every ground cell with a door to a cave, for a continent.
local function Doors(cont)
    if doors[cont] then return doors[cont] end
    local all = {}
    for k, raw in ipairs(WayfinderLand.caves and WayfinderLand.caves[cont] or {}) do
        for d = 1, #raw[4], 7 do
            local cell = Digits(raw[4], d + 3, 2) * SIDE + Digits(raw[4], d + 5, 2)
            all[cell] = all[cell] or {}
            table.insert(all[cell], UNDER + k * ROOM + Digits(raw[4], d, 3))
        end
    end
    doors[cont] = all
    return all
end

local function Node(cont, id)
    local k = math.floor((id - UNDER) / ROOM)
    return Cave(cont, k), id - UNDER - k * ROOM
end

--- The cave nodes within some yards of a world place, nearest first: { id, yards, deep, z, land }.
local function Below(cont, x, y, yards)
    local out = {}
    for k, raw in ipairs(WayfinderLand.caves and WayfinderLand.caves[cont] or {}) do
        local b = raw[1]
        if x >= b[1] - yards and x <= b[4] + yards and y >= b[2] - yards and y <= b[5] + yards then
            local cave = Cave(cont, k)
            local r, c, far = 32 * N - x / CELL - 0.5, 32 * N - y / CELL - 0.5, (yards / CELL) ^ 2
            for i = 1, #cave.r do
                local d = (cave.r[i] - r) ^ 2 + (cave.c[i] - c) ^ 2
                if d <= far then
                    out[#out + 1] = { id = UNDER + k * ROOM + i, yards = math.sqrt(d) * CELL, deep = cave.deep[i],
                        z = cave.z[i], land = cave.land }
                end
            end
        end
    end
    table.sort(out, function(a, b) return a.yards < b.yards end)
    return out
end
Path.Below, Path.Cave, Path.Doors = Below, Cave, Doors

--- Where on foot to aim for, to get from one place to another.
-- Args:
--   cont, px, py, tx, ty: as for Path.Toward; inside: whether you're indoors; above: the step is on top, not in a cave;
--   height: how high you were last, where it's known, to tell one floor of a cave from another.
-- Returns:
--   the number you start from, a set of numbers that are the goal, the goal's row and column, and "there", "cave",
--   "link" or "near"; or nothing when there's no telling.
local function Aim(cont, px, py, tx, ty, inside, above, height)
    local pr, pc = Cell(px, py)
    local start, home
    local function Floor()
        local best, score
        for _, n in ipairs(Below(cont, px, py, 15)) do
            local s = n.yards + (height and 2 * math.abs(n.z - height) or 0)
            if not best or s < score then best, score = n, s end
        end
        if best then start, home = best.id, best.land end
    end
    if inside then Floor() if not start then return end end
    if not start then
        local r, c = Near(pr, pc, 4, function(a, b) return Open(cont, a, b) end)
        if r then start, home = r * SIDE + c, Country(cont, r, c) else Floor() end
        if not start then
            r, c = Near(pr, pc, LEDGE, function(a, b) return Open(cont, a, b) end)
            if r then start, home = r * SIDE + c, Country(cont, r, c) end
        end
    end
    if not start then return end
    local function Mine(a, b) return Country(cont, a, b) == home end
    local tr, tc = Cell(tx, ty)
    local goals = {}
    local gr, gc = Near(tr, tc, 3, Mine)
    for _, reach in ipairs(above and {} or gr and { REACH } or { REACH, 3 * REACH }) do
        for _, n in ipairs(Below(cont, tx, ty, reach)) do
            if n.deep and n.land == home then goals[n.id] = true end
        end
        if next(goals) then return start, goals, tr, tc, "there" end
    end
    if gr then
        goals[gr * SIDE + gc] = true
        for _, n in ipairs(above and {} or Below(cont, tx, ty, REACH / 2)) do
            if n.land == home then goals[n.id] = true end
        end
        return start, goals, tr, tc, "there"
    end
    local ar, ac = Near(tr, tc, 3, function(a, b) return Open(cont, a, b) end)
    local away = ar and Country(cont, ar, ac)
    if not away then
        local n = Below(cont, tx, ty, 3 * REACH)[1]
        away = n and n.land
    end
    for _, l in ipairs(away and LINKS or {}) do
        for way = 0, 1 do
            local r1, c1 = Cell(l[2 + 2 * way], l[3 + 2 * way])
            local r2, c2 = Cell(l[4 - 2 * way], l[5 - 2 * way])
            r1, c1 = Near(r1, c1, 12, Mine)
            r2 = Near(r2, c2, 12, function(a, b) return Country(cont, a, b) == away end)
            if l[1] == cont and r1 and r2 then return start, { [r1 * SIDE + c1] = true }, r1, c1, "link" end
        end
    end
    local function Mouth(a, b) return Kind(cont, a, b) == 3 and Near(a, b, 3, Mine) ~= nil end
    local mr, mc = Near(tr, tc, 2 * LEDGE, Mouth)
    -- a camp on a shelf of its own: no cave under it and no mouth close by, but ground you can walk to a few steps
    -- away. (Earthseer Farsen's, 1 Jan 2027: it led to a hole in the hill 190 yards off.)
    if not mr and (above or not Below(cont, tx, ty, 3 * REACH)[1]) then
        gr, gc = Near(tr, tc, LEDGE, Mine)
        if gr then return start, { [gr * SIDE + gc] = true }, gr, gc, "there" end
    end
    if not mr then mr, mc = Near(tr, tc, math.floor(CAVE / CELL), Mouth) end
    if mr then
        gr, gc = Near(mr, mc, 3, Mine)
        return start, { [gr * SIDE + gc] = true }, gr, gc, "cave"
    end
    gr, gc = Near(tr, tc, 20, Mine)
    if gr then return start, { [gr * SIDE + gc] = true }, gr, gc, "near" end
end

--- A* over ground cells and cave nodes, as a coroutine that rests every SLICE places.
-- Args:
--   cont; start: a number; goals: a set of numbers; gr, gc: the row and column they're all near.
-- Returns:
--   the way as a list of { row, column, height or nil, deep }, or nothing.
local function Search(cont, start, goals, gr, gc)
    local slack = 0      -- how far the goals lie from gr, gc, so the estimate never says more than the way
    for id in pairs(goals) do
        local r, c = math.floor(id / SIDE), id % SIDE
        if id >= UNDER then
            local cave, i = Node(cont, id)
            r, c = cave.r[i], cave.c[i]
        end
        slack = math.max(slack, math.abs(r - gr) + math.abs(c - gc))
    end
    local gates = Doors(cont)
    local cost, from, done = { [start] = 0 }, {}, {}
    local heap, rank, size = { start }, { 0 }, 1
    local looked = 0
    local function Guess(a, b)
        local dr, dc = math.abs(a - gr), math.abs(b - gc)
        return 1.05 * math.max(0, math.max(dr, dc) + (DIAGONAL - 1) * math.min(dr, dc) - slack)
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
        if goals[u] then
            local way = {}
            while u do
                if u >= UNDER then
                    local cave, i = Node(cont, u)
                    way[#way + 1] = { cave.r[i], cave.c[i], cave.z[i], cave.deep[i] }
                else
                    way[#way + 1] = { math.floor(u / SIDE), u % SIDE }
                end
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
            local base = cost[u]
            local function Try(v, vr, vc, step)
                local g = base + step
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
            if u >= UNDER then
                local cave, i = Node(cont, u)
                local r, c, z = cave.r[i], cave.c[i], cave.z[i]
                for _, j in ipairs(cave.beside[i]) do
                    Try(u - i + j, cave.r[j], cave.c[j],
                        math.sqrt((cave.r[j] - r) ^ 2 + (cave.c[j] - c) ^ 2 + ((cave.z[j] - z) / CELL) ^ 2))
                end
                local cell = cave.out[i]
                if cell then
                    local vr, vc = math.floor(cell / SIDE), cell % SIDE
                    if COST[Kind(cont, vr, vc)] then Try(cell, vr, vc, math.sqrt((vr - r) ^ 2 + (vc - c) ^ 2)) end
                end
            else
                local ur, uc = math.floor(u / SIDE), u % SIDE
                local up, down = COST[Kind(cont, ur - 1, uc)], COST[Kind(cont, ur + 1, uc)]
                local left, right = COST[Kind(cont, ur, uc - 1)], COST[Kind(cont, ur, uc + 1)]
                if up then Try(u - SIDE, ur - 1, uc, up) end
                if down then Try(u + SIDE, ur + 1, uc, down) end
                if left then Try(u - 1, ur, uc - 1, left) end
                if right then Try(u + 1, ur, uc + 1, right) end
                for dr = -1, 1, 2 do
                    for dc = -1, 1, 2 do
                        if (dr < 0 and up or dr > 0 and down) and (dc < 0 and left or dc > 0 and right) then
                            local k = COST[Kind(cont, ur + dr, uc + dc)]
                            if k then Try(u + dr * SIDE + dc, ur + dr, uc + dc, k * DIAGONAL) end
                        end
                    end
                end
                for _, v in ipairs(gates[u] or {}) do
                    local cave, i = Node(cont, v)
                    Try(v, cave.r[i], cave.c[i], math.sqrt((cave.r[i] - ur) ^ 2 + (cave.c[i] - uc) ^ 2))
                end
            end
        end
    end
end
Path.Search, Path.Aim = Search, Aim

-- the step in hand: { key, cont, tx, ty, above, state, way, left, mouths, at, kind, job, tried, height }
local now = {}

--- Whether you're on a cave's floor and not on the hill over it.
-- The game says so for dens and mines, but calls Ironforge outdoors (2 Jan 2027: the arrow pointed through the
-- mountain). There the map you're on tells, and elsewhere the ground itself: nobody stands on rock too steep to walk
-- with a floor right under it.
-- Args:
--   cont, px, py: where you are.
-- Returns:
--   true or false.
local function Inside(cont, px, py)
    if IsIndoors and IsIndoors() then return true end
    local map = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
    if issecretvalue and issecretvalue(map) then map = nil end
    local r, c = Cell(px, py)
    if not (map and BURIED[map]) and Near(r, c, 2, function(a, b) return Open(cont, a, b) end) then return false end
    local n = Below(cont, px, py, 6)[1]
    return n and n.deep and true or false
end

local function Begin(px, py)
    now.tried, now.job = GetTime(), nil
    local start, goals, gr, gc, kind = Aim(now.cont, px, py, now.tx, now.ty, Inside(now.cont, px, py), now.above, now.height)
    if not start then now.state, now.way = "straight", nil return end
    now.kind, now.state = kind, now.way and "ready" or "working"
    now.job = coroutine.create(function() return Search(now.cont, start, goals, gr, gc) end)
end

--- Takes the way just found, with the yards left from each place along it, and the mouths it goes in and out by.
local function Take(way)
    now.job = nil
    if not way then now.state, now.way = "straight", nil return end
    now.left, now.mouths = { [#way] = 0 }, {}
    for i = #way - 1, 1, -1 do
        local a, b = way[i], way[i + 1]
        now.left[i] = now.left[i + 1]
            + math.sqrt((a[1] - b[1]) ^ 2 + (a[2] - b[2]) ^ 2 + (((a[3] or 0) - (b[3] or a[3] or 0)) / CELL) ^ 2 * (a[3] and 1 or 0)) * CELL
    end
    local i = 1
    while i <= #way do          -- a run of nodes counts as a cave when any of it is underground
        if way[i][3] then
            local first, deep = i, false
            while i <= #way and way[i][3] do deep = deep or way[i][4] i = i + 1 end
            if deep then now.mouths[#now.mouths + 1] = { first, i - 1 } end
        else
            i = i + 1
        end
    end
    now.way, now.at, now.state = way, 1, "ready"
end

--- The rest of the way in hand, for drawing.
-- Args:
--   most: the most places wanted; gap: the fewest yards between two of them.
-- Returns:
--   a list of { x, y, height in a cave } in world yards from where you are to the step, evenly spaced; empty when there's no way in hand.
function Path.Trail(most, gap)
    local out, way = {}, now.way
    if not way or now.inside or now.state == "straight" then return out end
    local left = now.left[now.at]
    local step, due = math.max(gap, left / most), nil
    due = left - step
    for i = now.at + 1, #way do
        if now.left[i] <= due and #out < most - 1 then
            local x, y = Middle(way[i][1], way[i][2])
            out[#out + 1], due = { x, y, way[i][3] }, now.left[i] - step
        end
    end
    if now.kind ~= "link" then out[#out + 1] = { now.tx, now.ty, way[#way][3] } end
    return out
end

--- The height of the cave floor you're on, worked out from the way you came, as the game won't tell it.
-- Args:
--   height: the floor to start from, after a reload; leave out to only ask.
-- Returns:
--   the height, or nil outside caves.
function Path.Floor(height)
    if height then now.height = height end
    return now.height
end

--- How the floor of the cave you're in rises and falls along the way (2 Jan 2027: "up and down not obvious").
-- Returns:
--   the yards up (below 0: down) over the next 30 yards of the way, and up to where it ends or leaves the cave; or
--   nothing outside caves, where heights aren't kept.
function Path.Rise()
    local way, at = now.way, now.at
    local from = way and way[at] and way[at][3]
    if not from or now.inside or now.state == "straight" then return end
    local ahead, last = nil, from
    for i = at + 1, #way do
        if not way[i][3] then break end
        last = way[i][3]
        if not ahead and now.left[at] - now.left[i] >= 30 then ahead = last - from end
    end
    return ahead or last - from, last - from
end

--- Which way to go now, called every tick. All places are world yards on one continent.
-- Args:
--   cont: the continent; px, py: you; tx, ty: the step; above: true when the step is on top of a cave, not in it.
-- Returns:
--   x, y to point at, the yards left on foot, the kind of way ("there", "link", "near"; "cave" when the yards are to a
--   mouth you go in by; "inside" in a cave with the step in it; "out" when they're to the mouth you leave by), and the
--   yards of the whole way; or nothing, when straight at it is the best there is.
function Path.Toward(cont, px, py, tx, ty, above)
    if not WayfinderLand or not WayfinderLand.continents[cont] or Path.off then return end
    local key = ("%d:%.0f:%.0f:%s"):format(cont, tx, ty, tostring(above))
    if now.key ~= key then
        now = { key = key, cont = cont, tx = tx, ty = ty, above = above, height = now.height }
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
    local pr, pc = 32 * N - px / CELL - 0.5, 32 * N - py / CELL - 0.5
    local way, best, score, at, inside = now.way, nil, nil, now.at, Inside(cont, px, py)
    for i = math.max(1, now.at - 15), math.min(#way, now.at + 60) do
        -- on the hill you aren't at the nodes under it, and in the cave you aren't at the cells over it
        -- and a tunnel or a winding stair may pass over itself, so in a cave a place further along the way has to be
        -- that much nearer to you, and one more than STRAY yards along isn't where you are
        local other = way[i][4] and not inside or inside and not way[i][3]
            or way[i][3] and math.abs(now.left[i] - now.left[now.at]) > STRAY
        if not other or math.abs(i - now.at) <= 4 then
            local d = (way[i][1] - pr) ^ 2 + (way[i][2] - pc) ^ 2
            local t = math.sqrt(d) * CELL
                + (way[i][3] and 0.3 * math.max(0, math.abs(now.left[i] - now.left[now.at]) - 6) or 0)
                + (i < now.at and 6 or 0)    -- and back the way you came more so: a stair turns over its own last step
            if not score or t <= score then best, score, at = d, t, i end
        end
    end
    now.at, now.height = at, way[at][3]
    if (not best or math.sqrt(best) * CELL > STRAY) and not now.job and GetTime() - now.tried > AGAIN then Begin(px, py) end
    if #way - at <= (way[#way][3] and 1 or 4) and best and math.sqrt(best) * CELL < STRAY then
        now.inside = now.kind == "cave" or now.kind == "near" or nil   -- at the mouth: straight on from here
        if now.kind ~= "link" then return end
    end
    local aim = math.min(#way, at + 1)
    if way[aim][3] then
        while aim < #way and way[aim + 1][3] and now.left[at] - now.left[aim + 1] <= STRIDE do aim = aim + 1 end
    else
        for i = at + 2, math.min(#way, at + math.floor(LOOK / CELL)) do
            if way[i][3] then break end
            if Clear(cont, px, py, way[i][1], way[i][2]) then aim = i end
        end
    end
    -- never a place you're as good as standing on: at a mouth that turned you back and forth
    while aim < #way and ((way[aim][1] - pr) ^ 2 + (way[aim][2] - pc) ^ 2) * CELL * CELL < 25 do aim = aim + 1 end
    local x, y = Middle(way[aim][1], way[aim][2])
    local rest = now.left[at]
    for _, m in ipairs(now.mouths) do
        if at < m[1] then return x, y, rest - now.left[m[1]], "cave", rest end
        if at < m[2] then
            if m[2] == #way then return x, y, rest, "inside", rest end
            return x, y, rest - now.left[m[2]], "out", rest
        end
    end
    if now.kind ~= "link" then
        local ex, ey = Middle(way[#way][1], way[#way][2])
        rest = rest + math.sqrt((ex - tx) ^ 2 + (ey - ty) ^ 2)
    end
    return x, y, rest, now.kind, rest
end
