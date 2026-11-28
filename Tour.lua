-- Tour: the shortest open walk through a set of points from where you stand, for the live Quest and Gather modes.
--
-- Nearest neighbour builds it (always walk to the closest point not yet visited), then 2-opt improves it: for
-- every pair of legs A-B and C-D, if A-C plus B-D is shorter, reverse the stretch between them, which uncrosses a
-- crossing. Repeat until no reversal helps. The walk starts at you and does not come back (an open path), so the
-- last leg has no end to reconnect: reversing a tail that runs to the end only swaps one leg. Distances are
-- straight lines on whatever plane the points are given in (world yards in game).

local _, ns = ...

local MAX_PASSES = 50  -- a cap on 2-opt passes; real tours settle in a handful

--- Straight-line distance between two points.
-- Args:
--   a: a table with x and y.
--   b: a table with x and y.
-- Returns:
--   The distance, in the points' own units.
local function Dist(a, b)
    local dx, dy = a.x - b.x, a.y - b.y
    return math.sqrt(dx * dx + dy * dy)
end

--- Length of an open walk from a start through points in order.
-- Args:
--   start: a table with x and y, where the walk begins.
--   path: an array of tables with x and y.
-- Returns:
--   The total length.
local function Length(start, path)
    local total, from = 0, start
    for _, p in ipairs(path) do
        total, from = total + Dist(from, p), p
    end
    return total
end

--- Nearest-neighbour order from a start.
-- Args:
--   start: a table with x and y.
--   points: an array of tables with x and y; not changed.
-- Returns:
--   A new array holding the same points in visiting order.
local function Nearest(start, points)
    local left, out, from = {}, {}, start
    for i, p in ipairs(points) do left[i] = p end
    while #left > 0 do
        local best, bestD = 1, math.huge
        for i, p in ipairs(left) do
            local d = Dist(from, p)
            if d < bestD then best, bestD = i, d end
        end
        from = table.remove(left, best)
        out[#out + 1] = from
    end
    return out
end

--- Improve an open walk with 2-opt, in place, keeping the start fixed.
-- Args:
--   start: a table with x and y, the fixed first stop (not in path).
--   path: an array of tables with x and y; reordered in place.
-- Returns:
--   The same path array.
local function TwoOpt(start, path)
    local n = #path
    local function At(i) if i == 0 then return start end return path[i] end
    for _ = 1, MAX_PASSES do
        local better = false
        for i = 1, n - 1 do
            for j = i + 1, n do
                -- reverse path[i..j]: legs (i-1, i) and (j, j+1) become (i-1, j) and (i, j+1)
                local a, b, c, d = At(i - 1), path[i], path[j], path[j + 1]
                local before = Dist(a, b) + (d and Dist(c, d) or 0)
                local after = Dist(a, c) + (d and Dist(b, d) or 0)
                if after < before - 1e-9 then
                    local lo, hi = i, j
                    while lo < hi do
                        path[lo], path[hi] = path[hi], path[lo]
                        lo, hi = lo + 1, hi - 1
                    end
                    better = true
                end
            end
        end
        if not better then break end
    end
    return path
end

--- The shortest open tour through points from a start: nearest neighbour, then 2-opt.
-- Args:
--   start: a table with x and y, where you stand.
--   points: an array of tables with x and y (any other fields are kept); not changed.
-- Returns:
--   A new array of the same points in visiting order.
local function Tour(start, points)
    return TwoOpt(start, Nearest(start, points))
end

ns.Tour = { Tour = Tour, Nearest = Nearest, TwoOpt = TwoOpt, Length = Length, Dist = Dist }
