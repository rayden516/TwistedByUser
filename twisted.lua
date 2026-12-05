-- Storm Tracker | Twisted (Roblox) | Matcha
-- Based on rayden516's Twisted script. Menu: gamesense_lib by Interception-m.

if _G.StormTrackerCleanup then pcall(_G.StormTrackerCleanup) end

local LIB_URL = "https://raw.githubusercontent.com/Interception-m/Matcha-UI-Shit/0de12287161e65aca196a5950d2be2d30e013cc5/gamesense_lib.lua"
local loaded, Library = pcall(function()
    loadstring(game:HttpGet(LIB_URL))()
    return _G.Library
end)
if not loaded or type(Library) ~= "table" then
    warn("[Storm Tracker] Couldn't load the UI library: " .. tostring(Library))
    return
end

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Http = game:GetService("HttpService")
local LocalPlayer = Players.LocalPlayer
local myUserId = tostring(LocalPlayer.UserId)

local STUD_M = 0.28
local STUD_MPH = 0.627
local SCAN_EVERY, DATA_EVERY, HISTORY = 0.5, 0.1, 3
local SMOOTH = 0.05
local SEGMENTS, RING = 10, 32
local CIRCLE = {}
for i = 0, RING do CIRCLE[i] = { math.cos(i / RING * math.pi * 2), math.sin(i / RING * math.pi * 2) } end
local FONT = (Drawing.Fonts and Drawing.Fonts.System) or 2
local WHITE = Color3.new(1, 1, 1)
local RED = Color3.new(1, 0.15, 0.15)
local PROBE_TEXT = { over = "tornado is on it", wait = "hit - wait for the wind to pass", collect = "HIT - safe to pick up", winds = "in the wind" }
local PROBE_COLOR = {
    over = RED, incoming = Color3.new(1, 1, 0), wait = Color3.new(1, 0.6, 0), winds = Color3.new(1, 0.6, 0),
    collect = Color3.new(0.3, 1, 0.3), miss = Color3.new(0.8, 0.8, 0.8),
}

local O, pendingOffsets, offsetsVersion
local offsetsState = "unavailable"
do
    local ok, data = pcall(function()
        return Http:JSONDecode(game:HttpGet("https://offsets.imtheo.lol/offsets.json"))
    end)
    local t = ok and type(data) == "table" and data.Offsets
    local want = {
        prim = { "BasePart", "Primitive" }, rot = { "Primitive", "Rotation" }, pos = { "Primitive", "Position" },
        vel = { "Primitive", "AssemblyLinearVelocity" }, ang = { "Primitive", "AssemblyAngularVelocity" },
        world = { "Workspace", "World" }, grav = { "World", "Gravity" },
    }
    local got, complete = {}, type(t) == "table"
    for key, path in pairs(want) do
        local v = complete and t[path[1]] and t[path[1]][path[2]]
        if type(v) == "number" then got[key] = v else complete = false end
    end
    if complete then
        pendingOffsets, offsetsState = got, "not checked yet"
        offsetsVersion = tostring(data["Roblox Version"])
        print("[Storm Tracker] Offsets loaded for " .. offsetsVersion .. ". They're checked against your game before anything is written.")
    else
        warn("[Storm Tracker] Couldn't load offsets. Movement tools are off, the ESP still works.")
    end
end

local function len2(x, z) return math.sqrt(x * x + z * z) end

local function velocityOf(s)
    local n = #s
    if n < 2 or s[n].t - s[1].t < 0.45 then return 0, 0 end
    local mt, mx, mz = 0, 0, 0
    for i = 1, n do mt, mx, mz = mt + s[i].t, mx + s[i].x, mz + s[i].z end
    mt, mx, mz = mt / n, mx / n, mz / n
    local stt, stx, stz = 0, 0, 0
    for i = 1, n do
        local dt = s[i].t - mt
        stt, stx, stz = stt + dt * dt, stx + dt * (s[i].x - mx), stz + dt * (s[i].z - mz)
    end
    return stx / stt, stz / stt
end

local function closestApproach(dx, dz, vx, vz, horizon)
    local vv = vx * vx + vz * vz
    local t = 0
    if vv > 1e-6 then t = math.max(0, math.min(horizon, -(dx * vx + dz * vz) / vv)) end
    return t, len2(dx + vx * t, dz + vz * t)
end

local function interceptTime(dx, dz, vx, vz, speed, lead)
    if speed <= 0 then return nil end
    local a = vx * vx + vz * vz - speed * speed
    local b = 2 * (dx * vx + dz * vz + speed * speed * lead)
    local c = dx * dx + dz * dz - speed * speed * lead * lead
    local t
    if math.abs(a) < 1e-6 then
        if b >= 0 then return nil end
        t = -c / b
    else
        local disc = b * b - 4 * a * c
        if disc < 0 then return nil end
        t = (-b - math.sqrt(disc)) / (2 * a)
    end
    if t < lead - 1e-6 then return nil end
    return t
end

local function fieldArrival(dx, dz, vx, vz, radius)
    local c = dx * dx + dz * dz - radius * radius
    if c <= 0 then return 0 end
    local a = vx * vx + vz * vz
    local b = 2 * (dx * vx + dz * vz)
    local disc = b * b - 4 * a * c
    if a < 1e-6 or b >= 0 or disc < 0 then return nil end
    return (-b - math.sqrt(disc)) / (2 * a)
end

local function flyVelocity(lx, ly, lz, rx, rz, forward, strafe, lift, speed)
    local x = lx * forward + rx * strafe
    local y = ly * forward + lift
    local z = lz * forward + rz * strafe
    local m = math.sqrt(x * x + y * y + z * z)
    if m < 1e-6 then return 0, 0, 0 end
    return x / m * speed, y / m * speed, z / m * speed
end

local function yawToward(cx, cz, dx, dz)
    local angle = math.atan2(cz * dx - cx * dz, cx * dx + cz * dz)
    return math.max(-6, math.min(6, angle * 5))
end

local function approach(current, target, dt, tau)
    return current + (target - current) * (1 - math.exp(-dt / tau))
end

local function levelRate(ux, uy, uz, fx, fz)
    if uy < -0.5 then return fx * 4, fz * 4 end
    return -uz * 4, ux * 4
end

local function perFrame(fraction, dt)
    return 1 - (1 - math.max(0, math.min(1, fraction))) ^ (dt * 60)
end

local function outlook(threats, reach)
    local hit, winds, miss, missT
    for _, w in ipairs(threats) do
        local h = fieldArrival(w.dx, w.dz, w.vx, w.vz, w.core + reach)
        local a = fieldArrival(w.dx, w.dz, w.vx, w.vz, w.field)
        if h and h <= 600 and (not hit or h < hit) then hit = h end
        if a and a <= 600 and (not winds or a < winds) then winds = a end
        if not h then
            local t, d = closestApproach(w.dx, w.dz, w.vx, w.vz, 600)
            if t > 0 and (not miss or d < miss) then miss, missT = d, t end
        end
    end
    return hit, winds, miss, missT
end

local function probeStatus(hit, winds, miss, wasHit)
    if hit == 0 then return "over" end
    if hit then return "incoming" end
    if wasHit then return (winds and winds <= 30) and "wait" or "collect" end
    if miss then return "miss" end
    if winds == 0 then return "winds" end
    return "idle"
end

local ON_SPOT = 40

local function spotState(rx, rz, vx, vz, core, field, dist, speed, lead, arrived)
    local t, off = closestApproach(rx, rz, vx, vz, 600)
    if t <= 0 then return "passed" end
    local winds = fieldArrival(rx, rz, vx, vz, field)
    if off > core + 40 or not winds then return "missed" end
    if dist <= (arrived and 3 * ON_SPOT or ON_SPOT) then return "on", winds end
    if arrived then return "left" end
    if winds < dist / speed + lead then return "late" end
    return "go", winds
end

local function pickTarget(list, current, strongest)
    local best, kept
    for _, c in ipairs(list) do
        local stronger = strongest and best and (c.winds or 0) - (best.winds or 0) or 0
        if not best or stronger > 0 or (stronger == 0 and c.dist < best.dist) then best = c end
        if c.key == current then kept = c end
    end
    if not kept or kept == best then return best end
    local clearly
    if strongest then
        clearly = (best.winds or 0) > (kept.winds or 0) + 10
    else
        clearly = best.dist < kept.dist * 2 / 3
    end
    return clearly and best or kept
end

local function aimedAt(list, lx, lz, slack)
    local best, bestOff
    for _, c in ipairs(list) do
        local d = len2(c.dx, c.dz)
        if d > 1 then
            local angle = math.abs(math.atan2(lx * c.dz - lz * c.dx, lx * c.dx + lz * c.dz))
            local off = angle - math.atan(c.core / d)
            if off <= slack and (not bestOff or off < bestOff) then best, bestOff = c.key, off end
        end
    end
    return best
end

local function escapeHeading(threats, speed)
    local bx, bz, bestIn, bestGap
    for i = 0, 35 do
        local angle = i * math.pi / 18
        local ux, uz = math.cos(angle), math.sin(angle)
        local inside, gap = 0, math.huge
        for s = 1, 60 do
            local worst = math.huge
            for _, w in ipairs(threats) do
                local d = len2(w.dx + (w.vx - ux * speed) * s, w.dz + (w.vz - uz * speed) * s) - w.field
                if d < worst then worst = d end
            end
            if worst < 0 then inside = inside + 1 end
            if worst < gap then gap = worst end
        end
        if not bestIn or inside < bestIn or (inside == bestIn and gap > bestGap) then
            bx, bz, bestIn, bestGap = ux, uz, inside, gap
        end
    end
    return bx, bz
end

local function tripRisk(threats, sx, sz, drive, stay, awaited)
    local ux, uz = 0, 0
    if drive > 0 then ux, uz = sx / drive, sz / drive end
    local route, atSpot = false, false
    for _, w in ipairs(threats) do
        local _, d = closestApproach(w.dx, w.dz, w.vx - ux, w.vz - uz, drive)
        if d < w.field then route = true end
        if w ~= awaited then
            local _, near = closestApproach(w.dx + w.vx * drive - sx, w.dz + w.vz * drive - sz, w.vx, w.vz, stay)
            if near < w.field then atSpot = true end
        end
    end
    return route, atSpot
end

local function toRadar(dx, dz, lx, lz, scale)
    return (dz * lx - dx * lz) * scale, -(dx * lx + dz * lz) * scale
end

local function clipToDisk(x1, y1, x2, y2, r)
    if x2 * x2 + y2 * y2 <= r * r then return x2, y2 end
    local dx, dy = x2 - x1, y2 - y1
    local a, b, c = dx * dx + dy * dy, 2 * (x1 * dx + y1 * dy), x1 * x1 + y1 * y1 - r * r
    local s = (-b + math.sqrt(math.max(0, b * b - 4 * a * c))) / (2 * a)
    return x1 + dx * s, y1 + dy * s
end

local function autoVelocity(ex, ey, ez, speed)
    local h = len2(ex, ez)
    local vy = math.max(-60, math.min(80, ey * 2))
    local go = math.min(speed, h * 1.5)
    if ey > 20 then go = go * 0.2 end
    if h < 1e-3 then return 0, vy, 0 end
    return ex / h * go, vy, ez / h * go
end

local function selfTest()
    local function eq(a, b) assert(a and math.abs(a - b) < 1e-4, tostring(a) .. " ~= " .. tostring(b)) end
    local t, d = closestApproach(100, 50, -10, 0, 600)
    eq(t, 10) eq(d, 50)
    t, d = closestApproach(100, 0, 10, 0, 600)
    eq(t, 0) eq(d, 100)
    eq(interceptTime(300, 0, 0, 0, 100, 10), 13)
    eq(interceptTime(1000, 0, -50, 0, 50, 0), 10)
    assert(interceptTime(100, 0, 200, 0, 100, 0) == nil, "outrun case")
    eq(fieldArrival(1000, 0, -50, 0, 200), 16)
    eq(fieldArrival(100, 0, -50, 0, 200), 0)
    assert(fieldArrival(1000, 0, 50, 0, 200) == nil, "moving away")
    local fx, fy, fz = flyVelocity(0, 0, -1, 1, 0, 1, 0, 0, 100)
    eq(fx, 0) eq(fy, 0) eq(fz, -100)
    eq(yawToward(1, 0, 0, -1), 6) eq(yawToward(0, -1, 1, 0), -6) eq(yawToward(1, 0, 1, 0), 0)
    eq(approach(approach(0, 100, 1 / 120, 0.2), 100, 1 / 120, 0.2), approach(0, 100, 1 / 60, 0.2))
    for _, up in ipairs({ { 0.5, 0, 0.866 }, { 0, 0.5, 0.866 }, { -0.5, 0, 0.866 } }) do
        local ux, uz, uy = up[1], up[2], up[3]
        local wx, wz = levelRate(ux, uy, uz, 0, -1)
        assert(wz * ux - wx * uz > 0, "leveling must raise the up vector")
    end
    eq(perFrame(0.5, 1 / 60), 0.5)
    local half = perFrame(0.5, 1 / 120)
    eq(half + (1 - half) * half, 0.5)
    local vx, vz = velocityOf({ { t = 0, x = 0, z = 0 }, { t = 2, x = 20, z = -10 } })
    eq(vx, 10) eq(vz, -5)
    local hit, winds, miss = outlook({ { dx = 1000, dz = 0, vx = -50, vz = 0, core = 30, field = 200 } }, 0)
    eq(hit, 19.4) eq(winds, 16)
    assert(probeStatus(hit, winds, miss, false) == "incoming", "probe status")
    assert(escapeHeading({ { dx = 100, dz = 0, vx = 0, vz = 0, field = 300 } }, 100) < -0.95, "escape heading")
    local px, py = toRadar(0, -10, 0, -1, 2)
    eq(px, 0) eq(py, -20)
    assert(spotState(1000, 0, -50, 0, 30, 200, 500, 100, 5) == "go", "spot state")
    assert(pickTarget({ { key = 1, dist = 900 }, { key = 2, dist = 100 } }, nil, false).key == 2, "target")
end

local mathOk, mathErr = pcall(selfTest)
if not mathOk then warn("[Storm Tracker] Math self-test failed, predictions are off: " .. tostring(mathErr)) end

local function say(message, delay, position)
    Library:Notify({ Message = message, Delay = delay or 3, Position = position })
end

local function valid(p)
    return p and p.X == p.X and p.Y == p.Y and p.Z == p.Z
        and math.abs(p.X) < 1e7 and math.abs(p.Y) < 1e7 and math.abs(p.Z) < 1e7
end

local function child(inst, ...)
    for _, name in ipairs({ ... }) do
        if not inst then return nil end
        inst = inst:FindFirstChild(name)
    end
    return inst
end

local function partPos(part)
    if not part or not part.Parent then return nil end
    local p = part.Position
    if valid(p) then return p end
end

local function character()
    local c = LocalPlayer.Character
    return c and c:FindFirstChild("HumanoidRootPart"), c and c:FindFirstChild("Humanoid")
end

local function myProbeModels()
    local out = {}
    local folder = child(workspace, "player_related", "probes")
    if folder then
        for _, m in ipairs(folder:GetChildren()) do
            local n = m.Name
            if m:IsA("Model") and (n == myUserId or (myUserId ~= "0" and n:find(myUserId, 1, true))) then
                out[#out + 1] = m
            end
        end
    end
    return out
end

local function findProbePart(probe)
    local mesh = probe:FindFirstChild("mesh")
    if not mesh then return nil end
    local fallbackMesh, fallbackBase
    for _, c in ipairs(mesh:GetChildren()) do
        if c:IsA("MeshPart") then
            if c.Name:find("Tower Probe_Cylinder") then return c end
            fallbackMesh = fallbackMesh or c
        elseif c:IsA("BasePart") then
            fallbackBase = fallbackBase or c
        end
    end
    return fallbackMesh or fallbackBase
end

local car = {}
local function findChassis()
    if car.part and car.part.Parent then return car.part end
    car.part, car.prim = nil, nil
    if car.retry and os.clock() < car.retry then return nil end
    car.retry = os.clock() + 0.5
    local model = child(workspace, "player_related", "cars", myUserId)
    if not model then return nil end
    for _, d in ipairs(model:GetDescendants()) do
        if d:IsA("BasePart") and d.Name == "chassis" then
            car.part = d
            return d
        end
    end
end

local function stormWinds(model)
    local configs = model:FindFirstChild("configs")
    local value = configs and configs:FindFirstChild("winds")
    local config = value and value:IsA("ValueBase") and type(value.Value) == "number" and value.Value or nil
    local parts
    local folder = model:FindFirstChild("wind")
    if folder then
        for _, part in ipairs(folder:GetChildren()) do
            local v = part:GetAttribute("winds")
            if type(v) == "number" and (not parts or v > parts) then parts = v end
        end
    end
    local winds = config
    if parts and (not winds or parts > winds) then winds = parts end
    return winds, config, parts
end

local function describe(model, out)
    for _, top in ipairs(model:GetChildren()) do
        out("    " .. top.Name .. " (" .. top.ClassName .. ")")
        for _, inner in ipairs(top:GetChildren()) do
            local value = inner:IsA("ValueBase") and (" = " .. tostring(inner.Value)) or ""
            out("        " .. inner.Name .. " (" .. inner.ClassName .. ")" .. value)
        end
    end
end

local unpackv = table.unpack or unpack

local function readPrim(part)
    if not O or not part then return nil end
    local ptr = memory_read("uintptr_t", part.Address + O.prim)
    if type(ptr) == "number" and ptr ~= 0 then return ptr end
end

local function carPrim()
    local chassis = findChassis()
    if not chassis then return nil end
    car.prim = car.prim or readPrim(chassis)
    return car.prim, chassis
end

local function readVec(addr)
    return memory_read("float", addr), memory_read("float", addr + 4), memory_read("float", addr + 8)
end

local function writeVec(addr, x, y, z)
    memory_write("float", addr, x)
    memory_write("float", addr + 4, y)
    memory_write("float", addr + 8, z)
end

local gravityRejected
local function gravityAddr()
    if not O or gravityRejected then return nil end
    local ok, world = pcall(memory_read, "uintptr_t", workspace.Address + O.world)
    if ok and type(world) == "number" and world ~= 0 then return world + O.grav end
end

local function readGravity()
    local addr = gravityAddr()
    if not addr then return nil end
    local ok, g = pcall(memory_read, "float", addr)
    if ok and type(g) == "number" and g > 0 and g < 10000 then return g, addr end
end

local function positionThrough(offsets, part)
    local ok, x, y, z = pcall(function()
        return readVec(memory_read("uintptr_t", part.Address + offsets.prim) + offsets.pos)
    end)
    local p = part.Position
    return ok and type(x) == "number" and (x - p.X) ^ 2 + (y - p.Y) ^ 2 + (z - p.Z) ^ 2 < 25, x, y, z
end

local offsetMisses = 0
local function verifyOffsets()
    if O or offsetsState ~= "not checked yet" then return end
    local hrp, chassis = character(), findChassis()
    if not (hrp or chassis) then return end
    if not ((hrp and positionThrough(pendingOffsets, hrp)) or (chassis and positionThrough(pendingOffsets, chassis))) then
        offsetMisses = offsetMisses + 1
        if offsetMisses >= 120 then
            offsetsState = "failed, movement tools disabled"
            say("Offsets don't match your game version. Movement tools are off.", 10)
        end
        return
    end
    O, offsetsState = pendingOffsets, "verified"
    local ok, real = pcall(function() return workspace.Gravity end)
    local g = readGravity()
    if ok and type(real) == "number" and real > 0 and not (g and math.abs(g - real) < 0.5) then
        gravityRejected = true
    end
end

local function obj(group, kind, props)
    local d = Drawing.new(kind)
    d.Visible = false
    d.Transparency = 1
    for k, v in pairs(props) do d[k] = v end
    local o = { d = d, Visible = false }
    group[#group + 1] = o
    return o
end

local function set(o, key, value)
    if o[key] ~= value then
        o[key] = value
        o.d[key] = value
    end
end

local function newText(group, z, size)
    return obj(group, "Text", { Center = true, Outline = true, Font = FONT, Size = size or 14, ZIndex = z or 4 })
end

local function newArrow(group)
    return obj(group, "Triangle", { Filled = true, ZIndex = 5 })
end

local function put(o, x, y, text, color)
    o.d.Position = Vector2.new(x, y)
    set(o, "Text", text)
    set(o, "Color", color)
    set(o, "Visible", true)
end

local function hide(group)
    for _, o in ipairs(group) do set(o, "Visible", false) end
end

local function destroy(group)
    for _, o in ipairs(group) do o.d:Remove() end
end

local tornadoes, probes = {}, {}

local function drop(e)
    destroy(e.objs)
    destroy(e.radar)
end

local radar = { objs = {} }
radar.back = obj(radar.objs, "Circle", { Filled = true, NumSides = 48, ZIndex = 6, Color = Color3.new(0, 0, 0), Transparency = 0.5 })
radar.edge = obj(radar.objs, "Circle", { Filled = false, NumSides = 48, Thickness = 1, ZIndex = 6, Color = Color3.new(0.5, 0.5, 0.5) })
radar.me = obj(radar.objs, "Triangle", { Filled = true, ZIndex = 8, Color = WHITE })
radar.car = obj(radar.objs, "Square", { Filled = true, Size = Vector2.new(6, 6), ZIndex = 7 })
radar.spot = obj(radar.objs, "Circle", { Radius = 5, NumSides = 16, Filled = false, Thickness = 2, ZIndex = 7 })

local extra = { objs = {} }
extra.spot = obj(extra.objs, "Circle", { Radius = 9, NumSides = 24, Filled = false, Thickness = 2, ZIndex = 3 })
extra.spotText = newText(extra.objs)
extra.spotArrow = newArrow(extra.objs)
extra.spotArrowText = newText(extra.objs, 6)
extra.car = newText(extra.objs)
extra.carArrow = newArrow(extra.objs)
extra.carArrowText = newText(extra.objs, 6)
extra.hud = newText(extra.objs, 4, 16)
extra.danger = newText(extra.objs, 6, 22)
extra.escape = newArrow(extra.objs)
extra.escapeText = newText(extra.objs, 6, 18)
extra.place = newText(extra.objs, 6, 22)

local function newTornado(part, model)
    local g = {}
    local e = { part = part, model = model, size = part.Size, samples = {}, vx = 0, vz = 0, objs = g }
    e.box = obj(g, "Square", { Filled = false, Thickness = 1, ZIndex = 3 })
    e.text = { newText(g), newText(g) }
    e.path = {}
    for i = 1, SEGMENTS do e.path[i] = obj(g, "Line", { Thickness = 2, ZIndex = 2 }) end
    e.tip = obj(g, "Circle", { Radius = 6, NumSides = 20, Filled = true, ZIndex = 3 })
    e.ring = {}
    for i = 1, RING do e.ring[i] = obj(g, "Line", { Thickness = 2, ZIndex = 1 }) end
    e.arrow = newArrow(g)
    e.arrowText = newText(g, 6)
    local r = {}
    e.radar = r
    e.dot = obj(r, "Circle", { Radius = 3, NumSides = 20, Filled = true, ZIndex = 7 })
    e.track = obj(r, "Line", { Thickness = 2, ZIndex = 7 })
    e.edge = {}
    for i = 1, RING do e.edge[i] = obj(r, "Line", { Thickness = 1, ZIndex = 7 }) end
    return e
end

local function newProbe()
    local g, r = {}, {}
    return {
        objs = g, box = obj(g, "Square", { Filled = false, Thickness = 1, ZIndex = 3 }), label = newText(g),
        radar = r, dot = obj(r, "Square", { Filled = true, Size = Vector2.new(6, 6), ZIndex = 7 }),
    }
end

local function scanTornadoes()
    local seen = {}
    local folder = child(workspace, "storm_related", "storms")
    if folder then
        for _, storm in ipairs(folder:GetChildren()) do
            local scan = storm:IsA("Model") and child(storm, "rotation", "tornado_scan")
            if scan and scan:IsA("BasePart") then
                local key = scan.Address
                seen[key] = true
                local e = tornadoes[key]
                if e then
                    e.part, e.model = scan, storm
                else
                    tornadoes[key] = newTornado(scan, storm)
                    print("[Storm Tracker] New tornado: " .. storm.Name)
                end
            end
        end
    end
    for key, e in pairs(tornadoes) do
        if not seen[key] then
            drop(e)
            tornadoes[key] = nil
        end
    end
end

local function scanProbes()
    local seen = {}
    for _, model in ipairs(myProbeModels()) do
        local part = findProbePart(model)
        if part then
            local key = model.Address
            seen[key] = true
            probes[key] = probes[key] or newProbe()
            probes[key].part = part
        end
    end
    for key, e in pairs(probes) do
        if not seen[key] then
            drop(e)
            probes[key] = nil
        end
    end
end

local ui, S, spot, danger = {}, {}, {}, {}
local pilot = {}
local hunt, spotTarget, lock
local SPOT_SLACK = 10
local frameTime = 1 / 60

local function readSettings()
    S.esp, S.box, S.info = ui.esp:Get(), ui.box:Get(), ui.info:Get()
    S.path, S.arrow, S.spot = ui.path:Get(), ui.arrow:Get(), ui.spot:Get()
    S.boxColor, S.textColor = ui.boxColor.Color, ui.infoColor.Color
    S.pathColor, S.arrowColor, S.spotColor = ui.pathColor.Color, ui.arrowColor.Color, ui.spotColor.Color
    S.range = ui.range:Get() / STUD_M
    S.horizon, S.lead = ui.horizon:Get(), ui.lead:Get()
    S.drive = ui.drive:Get() / STUD_MPH
    S.ring, S.ringColor, S.margin = ui.ring:Get(), ui.ringColor.Color, ui.margin:Get() / STUD_M
    S.warn, S.warnTime = ui.warn:Get(), ui.warnTime:Get()
    S.probe, S.probeColor = ui.probe:Get(), ui.probeColor.Color
    S.car, S.carColor = ui.car:Get(), ui.carColor.Color
    S.hud = ui.hud:Get()
    S.strongest, S.minWinds = ui.strongFirst:Get(), ui.minWinds:Get()
    S.reach = ui.reach:Get() / STUD_M
    S.escape = ui.escape:Get()
    S.radar, S.radarSize = ui.radar:Get(), ui.radarSize:Get()
    S.radarRange = ui.radarRange:Get() / STUD_M
    S.radarX, S.radarY = ui.radarX:Get() / 100, ui.radarY:Get() / 100
end

local function fieldRadius(size, winds)
    return math.max(size.X, size.Z) * 0.5 + S.margin * (1 + (winds or 0) / 80)
end

local function warnIfClose(e)
    if S.warn and e.arrival and e.arrival <= S.warnTime then
        if not e.warned then
            e.warned = true
            say(e.arrival == 0 and "You're inside the wind field - stay in your car"
                or string.format("The wind will reach you in %.0f s", e.arrival), 5, "Middle")
        end
    elseif not e.arrival or e.arrival > S.warnTime * 1.5 then
        e.warned = false
    end
end

local function coreOf(e) return math.max(e.size.X, e.size.Z) * 0.5 end

local function threatsAround(px, pz)
    local out = {}
    for _, e in pairs(tornadoes) do
        if e.pos then
            out[#out + 1] = {
                e = e, dx = e.pos.X - px, dz = e.pos.Z - pz, vx = e.vx, vz = e.vz,
                core = coreOf(e), field = e.field,
            }
        end
    end
    return out
end

local function spotFor(e, me, speed, lead)
    if not (e and e.pos and e.moving) then return nil end
    local early = e.field / len2(e.vx, e.vz)
    local t = interceptTime(e.pos.X - me.X, e.pos.Z - me.Z, e.vx, e.vz, speed, lead + early)
    if t and t <= 600 then return Vector3.new(e.pos.X + e.vx * t, me.Y - 3, e.pos.Z + e.vz * t) end
end

local function chooseTarget()
    if hunt then return tornadoes[hunt] end
    local list = {}
    for _, e in pairs(tornadoes) do
        if e.pos and (e == spotTarget or e.moving) and e.dist <= S.range and (not e.winds or e.winds >= S.minWinds) then
            list[#list + 1] = { key = e, winds = e.winds, dist = e.dist }
        end
    end
    local best = pickTarget(list, spotTarget, S.strongest)
    return best and best.key
end

local function riskAt(from, pos, speed, stay, e)
    local threats, awaited = threatsAround(from.X, from.Z), nil
    for _, w in ipairs(threats) do
        if w.e == e then awaited = w end
    end
    local sx, sz = pos.X - from.X, pos.Z - from.Z
    return tripRisk(threats, sx, sz, len2(sx, sz) / speed, stay, awaited)
end

local function monitorProbe(e, p)
    if e.at and (p - e.at).Magnitude > 20 and e.dist < 60 then e.wasHit, e.saidIn, e.saidOk = nil, nil, nil end
    e.at = p
    local hit, winds, miss, missT = outlook(threatsAround(p.X, p.Z), S.reach)
    if hit == 0 then e.wasHit = true end
    local kind = probeStatus(hit, winds, miss, e.wasHit)
    local note = PROBE_TEXT[kind]
    if kind == "incoming" then
        note = string.format("tornado reaches it in %.0f s", hit)
        if hit <= S.warnTime and not e.saidIn then
            e.saidIn = true
            say("Probe: " .. note, 5)
        end
    elseif kind == "miss" then
        note = string.format("tornado passes %.0f m away in %.0f s", miss * STUD_M, missT)
    elseif kind == "collect" and not e.saidOk then
        e.saidOk = true
        say("Probe: the tornado went over it - safe to pick up", 6)
    end
    if kind ~= "incoming" and kind ~= "over" and kind ~= "miss" then e.saidIn = nil end
    if kind == "incoming" or kind == "over" then e.saidOk = nil end
    e.kind, e.color = kind, PROBE_COLOR[kind]
    e.line = string.format("PROBE %.0f m", e.dist * STUD_M) .. (note and " | " .. note or "")
end

local function tracked(e) return tornadoes[e.part.Address] == e and e.pos and e.moving end

local function checkSpot(from, speed, lead)
    local e = lock.e
    return spotState(e.pos.X - lock.pos.X, e.pos.Z - lock.pos.Z, e.vx, e.vz, coreOf(e) + S.reach, e.field,
        len2(lock.pos.X - from.X, lock.pos.Z - from.Z), speed, lead, lock.arrived)
end

local function lockSpot(e, pos, now)
    lock = pos and { e = e, pos = pos, strongest = S.strongest, since = now } or nil
end

local function updateSpot(me, now)
    spot.pos, spot.place = nil, nil
    if pilot.goal then
        if pilot.kind ~= "spot" or not lock or not tracked(lock.e) or now - lock.since < 3 then return end
        local from = partPos(car.part) or me
        local speed, lead = ui.flySpeed:Get() / STUD_MPH, S.lead + ui.cruise:Get() / 25
        local state = checkSpot(from, speed, lead)
        if state == "go" or state == "on" then return end
        local pos = spotFor(lock.e, from, speed, lead + SPOT_SLACK)
        if pos then
            local route, atSpot = riskAt(from, pos, speed, lead, lock.e)
            if not (route or atSpot) then
                lockSpot(lock.e, pos, now)
                pilot.goal = Vector3.new(pos.X, pilot.goal.Y, pos.Z)
                say(state == "late" and "Autopilot: not enough time, moved the spot" or "Autopilot: the tornado changed path, moved the spot")
            end
        end
        return
    end
    if hunt and not tornadoes[hunt] then
        hunt = nil
        say("Your marked tornado is gone")
    end
    if not (S.spot and mathOk) then lock = nil return end
    if lock and lock.strongest ~= S.strongest then lock, spotTarget = nil, nil end
    if hunt or not (lock and lock.arrived and tracked(lock.e)) then spotTarget = chooseTarget() end
    if lock and lock.e ~= spotTarget then lock = nil end

    local state, winds, why
    if lock then
        if not tracked(lock.e) then
            lock = nil
        else
            state, winds = checkSpot(me, S.drive, S.lead)
            if state ~= "go" and state ~= "on" then
                if now - lock.since >= 3 then
                    why = state == "missed" and "the tornado changed course"
                        or state == "late" and "not enough time to reach the old one" or nil
                end
                lock = nil
            end
        end
    end
    if not lock then
        lockSpot(spotTarget, spotFor(spotTarget, me, S.drive, S.lead + SPOT_SLACK), now)
        if why then say((lock and "Probe spot moved: " or "Probe spot lost: ") .. why) end
        if not lock then
            if hunt and spotTarget and spotTarget.moving then
                spot.place, spot.safe = "CAN'T GET AHEAD OF YOUR TORNADO", false
            end
            return
        end
        state, winds = checkSpot(me, S.drive, S.lead)
    end

    local e = lock.e
    spot.pos = lock.pos
    local route, atSpot = riskAt(me, lock.pos, S.drive, S.lead, e)

    if state == "on" then
        lock.arrived = true
        local _, soonest = outlook(threatsAround(lock.pos.X, lock.pos.Z), S.reach)
        spot.safe = not soonest or soonest >= S.lead
        spot.place = not spot.safe and "TOO LATE TO PLACE - STAY IN YOUR CAR"
            or "PLACE NOW" .. (soonest and string.format(" - %.0f s until the wind arrives", soonest) or "")
        spot.text = "ON THE SPOT"
        return
    end
    spot.text = string.format("PROBE SPOT %.0f m%s | %s mph", (lock.pos - me).Magnitude * STUD_M,
        winds and string.format(" | wind arrives in %.0f s", winds) or "",
        e.winds and string.format("%.0f", e.winds) or "?")
    if route then spot.text = spot.text .. " | ROUTE CROSSES THE WIND" end
    if atSpot then spot.text = spot.text .. " | WIND AT THE SPOT" end
end

local function updateData(now)
    local cam = workspace.CurrentCamera
    local me = partPos((character())) or (cam and cam.Position)
    if not me then return end
    local threat
    for _, e in pairs(tornadoes) do
        local p = partPos(e.part)
        if p then
            local last = e.samples[#e.samples]
            if last and len2(p.X - last.x, p.Z - last.z) > 400 then e.samples = {} end
            e.samples[#e.samples + 1] = { t = now, x = p.X, z = p.Z }
            while #e.samples > 1 and now - e.samples[1].t > HISTORY do table.remove(e.samples, 1) end
            e.vx, e.vz = velocityOf(e.samples)
            e.size = e.part.Size
            e.dist = (p - me).Magnitude
            e.moving = len2(e.vx, e.vz) > 3
            e.cpaT, e.cpaD = closestApproach(p.X - me.X, p.Z - me.Z, e.vx, e.vz, 600)
            local winds = stormWinds(e.model)
            if not winds and not e.reported then
                e.reported = true
                print("[Storm Tracker] No wind data for " .. e.model.Name .. ". Use CONFIG > List tornadoes to see what it has.")
            end
            e.field = fieldRadius(e.size, winds)
            e.pos, e.winds = p, winds
            e.arrival = mathOk and fieldArrival(p.X - me.X, p.Z - me.Z, e.vx, e.vz, e.field) or nil
            if e.arrival and (not threat or e.arrival < threat) then threat = e.arrival end
            e.line1 = string.format("TORNADO %.0f m | winds %s", e.dist * STUD_M,
                winds and string.format("%.0f mph", winds) or "?")
            e.line2 = string.format("wind field %.0f m", e.field * STUD_M)
            if e.moving and mathOk then
                e.line2 = e.line2 .. (e.cpaT <= 0 and " | moving away"
                    or string.format(" | passes %.0f m away in %.0f s", e.cpaD * STUD_M, e.cpaT))
            end
            e.caption = e.line1
                .. (e.arrival == 0 and " | ON YOU" or e.arrival and string.format(" | wind in %.0f s", e.arrival) or "")
            warnIfClose(e)
        else
            e.dist, e.pos = nil, nil
        end
    end

    for _, e in pairs(probes) do
        local p = partPos(e.part)
        e.dist = p and (p - me).Magnitude
        if p and S.probe and mathOk then
            monitorProbe(e, p)
        else
            e.line = e.dist and string.format("PROBE %.0f m", e.dist * STUD_M)
            e.color, e.kind = nil, nil
        end
    end

    local carAt = S.car and partPos(car.part)
    car.caption = carAt and string.format("YOUR CAR %.0f m", (carAt - me).Magnitude * STUD_M)

    danger.text = nil
    if S.warn and threat and threat <= 60 then
        danger.inside = threat == 0
        danger.text = danger.inside and "IN THE WIND FIELD - STAY IN YOUR CAR"
            or string.format("WIND HITS YOU IN %.0f s", threat)
    end

    danger.ux = nil
    if S.escape and mathOk and threat and threat <= 60 then
        danger.ux, danger.uz = escapeHeading(threatsAround(me.X, me.Z), S.drive)
    end

    updateSpot(me, now)
    if pilot.goal then
        spot.pos = pilot.goal
        spot.text = string.format("AUTOPILOT %.0f m | press WASD to cancel", (pilot.goal - me).Magnitude * STUD_M)
    end
    for key, e in pairs(tornadoes) do
        e.tag = key == hunt and "[HUNTING]" or lock and lock.e == e and "[SPOT]" or nil
    end
end

local view = {}

local function w2s(p)
    local s, onScreen = WorldToScreen(p)
    if s and onScreen then return Vector2.new(s.X, s.Y) end
end

local function readView()
    local cam = workspace.CurrentCamera
    if not cam then return false end
    local vp, cf = cam.ViewportSize, cam.CFrame
    local half = math.tan(math.rad(cam.FieldOfView) * 0.5)
    if not (half > 0 and vp.Y > 0) then return false end
    view.w, view.h, view.k = vp.X, vp.Y, vp.Y * 0.5 / half
    view.pos, view.look, view.right, view.up = cam.Position, cf.LookVector, cf.RightVector, cf.UpVector
    return true
end

local function drawArrow(tri, label, p, color, caption)
    local rel = p - view.pos
    local dx, dy = rel:Dot(view.right), -rel:Dot(view.up)
    local m = len2(dx, dy)
    if m < 1e-3 then dx, dy, m = 0, 1, 1 end
    dx, dy = dx / m, dy / m
    local r = math.min(view.w, view.h) * 0.38
    local x, y = view.w / 2 + dx * r, view.h / 2 + dy * r
    tri.d.PointA = Vector2.new(x + dx * 16, y + dy * 16)
    tri.d.PointB = Vector2.new(x - dy * 8, y + dx * 8)
    tri.d.PointC = Vector2.new(x + dy * 8, y - dx * 8)
    set(tri, "Color", color)
    set(tri, "Visible", true)
    put(label, x - dx * 22, y - dy * 22 - 7, caption, color)
end

local function drawTornado(e, p, groundY)
    local depth = (p - view.pos):Dot(view.look)
    local s = depth > 1 and w2s(p)
    if s then
        set(e.arrow, "Visible", false)
        set(e.arrowText, "Visible", false)
        local h = math.max(8, e.size.Y * view.k / depth)
        local w = math.max(6, math.max(e.size.X, e.size.Z) * view.k / depth)
        local top = s.Y - h / 2
        local showBox = S.box and h < view.h * 4
        if showBox then
            e.box.d.Position = Vector2.new(s.X - w / 2, top)
            e.box.d.Size = Vector2.new(w, h)
            set(e.box, "Color", S.boxColor)
        end
        set(e.box, "Visible", showBox)
        if S.info then
            local y = math.max(2, top - 33)
            put(e.text[1], s.X, y, e.tag and (e.tag .. " " .. e.line1) or e.line1, e.tag and S.spotColor or S.textColor)
            put(e.text[2], s.X, y + 15, e.line2, S.textColor)
        else
            hide(e.text)
        end
    else
        set(e.box, "Visible", false)
        hide(e.text)
        if S.arrow then
            drawArrow(e.arrow, e.arrowText, p, e.tag and S.spotColor or S.arrowColor,
                e.tag and (e.tag .. " " .. e.caption) or e.caption)
        else
            set(e.arrow, "Visible", false)
            set(e.arrowText, "Visible", false)
        end
    end

    local showPath = mathOk and S.path and e.moving
    local horizon = showPath and math.min(600, S.horizon + e.field / len2(e.vx, e.vz)) or 0
    local prev = showPath and w2s(Vector3.new(p.X, groundY, p.Z))
    for i = 1, SEGMENTS do
        local t = i * horizon / SEGMENTS
        local nextPoint = showPath and w2s(Vector3.new(p.X + e.vx * t, groundY, p.Z + e.vz * t))
        local line = e.path[i]
        local visible = (prev and nextPoint) and true or false
        if visible then
            line.d.From = prev
            line.d.To = nextPoint
            set(line, "Color", S.pathColor)
        end
        set(line, "Visible", visible)
        prev = nextPoint
    end
    if prev then
        e.tip.d.Position = prev
        set(e.tip, "Color", S.pathColor)
    end
    set(e.tip, "Visible", prev and true or false)

    local last = S.ring and w2s(Vector3.new(p.X + e.field, groundY, p.Z))
    for i = 1, RING do
        local point = S.ring and w2s(Vector3.new(p.X + CIRCLE[i][1] * e.field, groundY, p.Z + CIRCLE[i][2] * e.field))
        local line = e.ring[i]
        local visible = (last and point) and true or false
        if visible then
            line.d.From = last
            line.d.To = point
            set(line, "Color", S.ringColor)
        end
        set(line, "Visible", visible)
        last = point
    end
end

local function hideAll()
    for _, e in pairs(tornadoes) do hide(e.objs) hide(e.radar) end
    for _, e in pairs(probes) do hide(e.objs) hide(e.radar) end
    hide(extra.objs)
    hide(radar.objs)
end

local function flatLook()
    local x, z = view.look.X, view.look.Z
    if len2(x, z) < 0.1 then x, z = view.up.X, view.up.Z end
    local m = len2(x, z)
    if m < 1e-6 then return 0, -1 end
    return x / m, z / m
end

local function line2d(o, x1, y1, x2, y2, color)
    o.d.From = Vector2.new(x1, y1)
    o.d.To = Vector2.new(x2, y2)
    set(o, "Color", color)
    set(o, "Visible", true)
end

local function drawRadar(origin)
    if not S.radar then
        hide(radar.objs)
        for _, e in pairs(tornadoes) do hide(e.radar) end
        for _, e in pairs(probes) do hide(e.radar) end
        return
    end
    local R = S.radarSize
    local cx, cy = view.w * S.radarX, view.h * S.radarY
    local scale = R / S.radarRange
    local lx, lz = flatLook()
    for _, o in ipairs({ radar.back, radar.edge }) do
        o.d.Position = Vector2.new(cx, cy)
        o.d.Radius = R
        set(o, "Visible", true)
    end
    radar.me.d.PointA = Vector2.new(cx, cy - 7)
    radar.me.d.PointB = Vector2.new(cx - 5, cy + 5)
    radar.me.d.PointC = Vector2.new(cx + 5, cy + 5)
    set(radar.me, "Visible", true)

    local function place(o, p, color, size)
        local x, y = toRadar(p.X - origin.X, p.Z - origin.Z, lx, lz, scale)
        local d = len2(x, y)
        local outside = d > R - 3
        if outside then x, y = x / d * (R - 3), y / d * (R - 3) end
        o.d.Position = Vector2.new(cx + x - size, cy + y - size)
        set(o, "Color", color)
        set(o, "Visible", true)
        return x, y, d, outside
    end

    for _, e in pairs(tornadoes) do
        local p = e.pos and (e.smooth or e.pos)
        if p then
            local x, y, d, outside = place(e.dot, p, e.tag and S.spotColor or S.boxColor, 0)
            local core = math.max(e.size.X, e.size.Z) * 0.5 * scale
            e.dot.d.Radius = outside and 3 or math.max(3, math.min(core, R - d))
            local rx, rz = p.X - origin.X, p.Z - origin.Z
            local px, py
            for i = 0, RING do
                local qx, qy = toRadar(rx + CIRCLE[i][1] * e.field, rz + CIRCLE[i][2] * e.field, lx, lz, scale)
                local inside = qx * qx + qy * qy <= R * R
                if i > 0 then
                    if inside and px then
                        line2d(e.edge[i], cx + px, cy + py, cx + qx, cy + qy, S.ringColor)
                    else
                        set(e.edge[i], "Visible", false)
                    end
                end
                if inside then px, py = qx, qy else px = nil end
            end
            if e.moving and not outside then
                local tx, ty = toRadar(rx + e.vx * 30, rz + e.vz * 30, lx, lz, scale)
                tx, ty = clipToDisk(x, y, tx, ty, R)
                line2d(e.track, cx + x, cy + y, cx + tx, cy + ty, S.pathColor)
            else
                set(e.track, "Visible", false)
            end
        else
            hide(e.radar)
        end
    end

    for _, e in pairs(probes) do
        if S.probe and e.at then place(e.dot, e.at, e.color or S.probeColor, 3) else hide(e.radar) end
    end

    local carAt = partPos(car.part)
    if carAt and len2(carAt.X - origin.X, carAt.Z - origin.Z) > 15 then
        place(radar.car, carAt, S.carColor, 3)
    else
        set(radar.car, "Visible", false)
    end
    if spot.pos then
        place(radar.spot, spot.pos, S.spotColor, 0)
    else
        set(radar.spot, "Visible", false)
    end
end

local function drawEscape()
    if not danger.ux then
        set(extra.escape, "Visible", false)
        set(extra.escapeText, "Visible", false)
        return
    end
    local lx, lz = flatLook()
    local x, y = toRadar(danger.ux, danger.uz, lx, lz, 1)
    local cx, cy = view.w / 2, view.h * 0.18 + 70
    extra.escape.d.PointA = Vector2.new(cx + x * 34, cy + y * 34)
    extra.escape.d.PointB = Vector2.new(cx - x * 14 - y * 18, cy - y * 14 + x * 18)
    extra.escape.d.PointC = Vector2.new(cx - x * 14 + y * 18, cy - y * 14 - x * 18)
    set(extra.escape, "Color", RED)
    set(extra.escape, "Visible", true)
    local angle = math.deg(math.atan2(x, -y))
    local word = math.abs(angle) <= 45 and "AHEAD" or math.abs(angle) > 135 and "BACK" or angle > 0 and "RIGHT" or "LEFT"
    put(extra.escapeText, cx, cy + 40, "ESCAPE: " .. word, RED)
end

local function renderEsp(dt)
    if not readView() then hideAll() return end
    local feet = partPos((character()))
    local alpha = 1 - math.exp(-dt / SMOOTH)

    for _, e in pairs(tornadoes) do
        local p = partPos(e.part)
        if S.esp and p and e.dist and e.dist <= S.range then
            local last = e.smooth
            if last and (p - last).Magnitude < 100 then p = last + (p - last) * alpha end
            e.smooth = p
            drawTornado(e, p, feet and feet.Y - 3 or p.Y - e.size.Y / 2)
        else
            e.smooth = nil
            hide(e.objs)
        end
    end

    for _, e in pairs(probes) do
        local p = S.probe and e.dist and e.dist <= S.range and partPos(e.part)
        local s = p and w2s(p)
        if s and e.line then
            local size = math.floor(50 * math.max(0.3, math.min(2, 1000 / math.max(e.dist, 1))))
            e.box.d.Position = Vector2.new(s.X - size / 2, s.Y - size / 2)
            e.box.d.Size = Vector2.new(size, size)
            local color = e.color or S.probeColor
            set(e.box, "Color", color)
            set(e.box, "Visible", true)
            put(e.label, s.X, s.Y - size / 2 - 15, e.line, color)
        else
            hide(e.objs)
        end
    end

    local target = (S.spot or pilot.goal) and spot.pos
    local s = target and w2s(target)
    if s then
        extra.spot.d.Position = s
        set(extra.spot, "Color", S.spotColor)
        set(extra.spot, "Visible", true)
        put(extra.spotText, s.X, s.Y + 12, spot.text, S.spotColor)
        set(extra.spotArrow, "Visible", false)
        set(extra.spotArrowText, "Visible", false)
    else
        set(extra.spot, "Visible", false)
        set(extra.spotText, "Visible", false)
        if target and not spot.place then
            drawArrow(extra.spotArrow, extra.spotArrowText, target, S.spotColor, spot.text)
        else
            set(extra.spotArrow, "Visible", false)
            set(extra.spotArrowText, "Visible", false)
        end
    end

    if S.spot and spot.place then
        put(extra.place, view.w / 2, view.h * 0.36, spot.place, spot.safe and PROBE_COLOR.collect or RED)
    else
        set(extra.place, "Visible", false)
    end

    local carAt = S.car and car.caption and partPos(car.part)
    if carAt and feet and (carAt - feet).Magnitude < 15 then carAt = nil end
    local cs = carAt and w2s(carAt)
    if cs then
        put(extra.car, cs.X, cs.Y, car.caption, S.carColor)
    else
        set(extra.car, "Visible", false)
    end
    if carAt and not cs then
        drawArrow(extra.carArrow, extra.carArrowText, carAt, S.carColor, car.caption)
    else
        set(extra.carArrow, "Visible", false)
        set(extra.carArrowText, "Visible", false)
    end

    if danger.text then
        put(extra.danger, view.w / 2, view.h * 0.18, danger.text,
            danger.inside and RED or Color3.new(1, 0.75, 0))
    else
        set(extra.danger, "Visible", false)
    end
    drawEscape()
    drawRadar(feet or view.pos)

    local prim = S.hud and carPrim()
    if prim then
        local vx, _, vz = readVec(prim + O.vel)
        local speed = len2(vx, vz)
        put(extra.hud, view.w / 2, view.h - 60, string.format("%.0f studs/s | %.0f mph", speed, speed * STUD_MPH), WHITE)
    else
        set(extra.hud, "Visible", false)
    end
end

local function carBoost(dt)
    local prim, chassis = carPrim()
    if not prim then return end
    local cf = chassis.CFrame
    local lx, lz = cf.LookVector.X, cf.LookVector.Z
    local rx, rz = cf.RightVector.X, cf.RightVector.Z
    local vx, vy, vz = readVec(prim + O.vel)
    local maxSpeed = ui.boostForce:Get() * 0.016
    local gap = math.max(0, maxSpeed - (vx * lx + vz * lz))
    local accel = gap * perFrame(0.3 + 0.5 * (gap / (maxSpeed + 1)), dt)
    local lateral = (vx * rx + vz * rz) * perFrame(ui.latDamp:Get(), dt)
    vx = vx + lx * accel - rx * lateral
    vz = vz + lz * accel - rz * lateral
    local h = len2(vx, vz)
    if h > maxSpeed then vx, vz = vx * maxSpeed / h, vz * maxSpeed / h end
    writeVec(prim + O.vel, vx, vy, vz)
    writeVec(prim + O.ang, 0, 0, 0)
end

local function carBrake(dt)
    local prim = carPrim()
    if not prim then return end
    local step = ui.brakeForce:Get() * dt * 60
    local vx, vy, vz = readVec(prim + O.vel)
    local h = len2(vx, vz)
    local ratio = math.max(0, 1 - math.min(1, step * 0.016 / math.max(h, 1)))
    if h * ratio < 0.5 then ratio = 0 end
    local vertical = math.max(0, 1 - math.min(1, step * 0.008 / math.max(math.abs(vy), 1)))
    writeVec(prim + O.vel, vx * ratio, vy * vertical, vz * ratio)
    writeVec(prim + O.ang, 0, 0, 0)
end

local function charBoost(dt, hrp)
    local prim = readPrim(hrp)
    local cam = workspace.CurrentCamera
    if not prim or not cam then return end
    local camPos, p = cam.Position, hrp.Position
    local lx, lz = p.X - camPos.X, p.Z - camPos.Z
    local lm = len2(lx, lz)
    if lm < 0.01 then return end
    lx, lz = lx / lm, lz / lm
    local mx, mz = 0, 0
    if iskeypressed(0x57) then mx, mz = mx + lx, mz + lz end
    if iskeypressed(0x53) then mx, mz = mx - lx, mz - lz end
    if iskeypressed(0x41) then mx, mz = mx + lz, mz - lx end
    if iskeypressed(0x44) then mx, mz = mx - lz, mz + lx end
    local mm = len2(mx, mz)
    if mm < 0.01 then return end
    local s = ui.cboostForce:Get() * 0.016 * dt / mm
    local px, py, pz = readVec(prim + O.pos)
    writeVec(prim + O.pos, px + mx * s, py, pz + mz * s)
    writeVec(prim + O.vel, 0, 0, 0)
end

local function axis(plus, minus)
    return (iskeypressed(plus) and 1 or 0) - (iskeypressed(minus) and 1 or 0)
end

local function held(bind)
    return (bind:Get() ~= "None" and bind:Active()) and 1 or 0
end

local flight = { on = false }

local function seated(chassis)
    local hrp = character()
    return hrp ~= nil and (hrp.Position - chassis.Position).Magnitude <= 25
end

local function steer(prim, chassis, tx, ty, tz, dt, fx, fz)
    local v = flight.v or { readVec(prim + O.vel) }
    flight.v = v
    v[1], v[2], v[3] = approach(v[1], tx, dt, 0.2), approach(v[2], ty, dt, 0.2), approach(v[3], tz, dt, 0.2)
    writeVec(prim + O.vel, v[1], v[2] + (readGravity() or 0) * dt * 0.5, v[3])
    local up, front = chassis.CFrame.UpVector, chassis.CFrame.LookVector
    local wx, wz = levelRate(up.X, up.Y, up.Z, front.X, front.Z)
    writeVec(prim + O.ang, wx, fx and yawToward(front.X, front.Z, fx, fz) or 0, wz)
end

local function carFly(dt)
    local prim, chassis = carPrim()
    local cam = workspace.CurrentCamera
    if not prim or not cam or not seated(chassis) then flight.v = nil return end
    local look, right = cam.CFrame.LookVector, cam.CFrame.RightVector
    local speed = ui.flySpeed:Get() / STUD_MPH * (1 + 1.5 * held(ui.boostKey))
    local tx, ty, tz = flyVelocity(look.X, look.Y, look.Z, right.X, right.Z,
        axis(0x57, 0x53), axis(0x44, 0x41), held(ui.flyUpKey) - held(ui.flyDownKey), speed)
    local flat = math.abs(look.X) + math.abs(look.Z) > 0.1
    steer(prim, chassis, tx, ty, tz, dt, flat and look.X or nil, look.Z)
end

local function startLanding()
    local prim, chassis = carPrim()
    if prim and seated(chassis) then
        flight.landing = { started = os.clock(), checked = os.clock(), y = chassis.Position.Y }
    end
end

local function stepLanding(dt)
    local land, now = flight.landing, os.clock()
    local prim, chassis = carPrim()
    if not prim or not seated(chassis) or now - land.started > 30 then flight.landing = nil return end
    if now - land.checked >= 0.3 then
        local y = chassis.Position.Y
        if math.abs(land.y - y) < 2 then flight.landing = nil return end
        land.y, land.checked = y, now
    end
    local vx, _, vz = readVec(prim + O.vel)
    writeVec(prim + O.vel, approach(vx, 0, dt, 0.5), -25, approach(vz, 0, dt, 0.5))
    local up, front = chassis.CFrame.UpVector, chassis.CFrame.LookVector
    local wx, wz = levelRate(up.X, up.Y, up.Z, front.X, front.Z)
    writeVec(prim + O.ang, wx, 0, wz)
end

local function stopFly()
    if not flight.on and not pilot.goal then return end
    flight.on, pilot.goal = false, nil
    local prim = carPrim()
    if prim then writeVec(prim + O.vel, 0, 0, 0) end
end

local carHold, charHold

local function holdCar(active)
    if not active then carHold = nil return end
    if carHold and not carHold.part.Parent then carHold = nil end
    if not carHold then
        local chassis = findChassis()
        local prim = readPrim(chassis)
        if not prim then return end
        local rot = {}
        for i = 0, 8 do rot[i + 1] = memory_read("float", prim + O.rot + i * 4) end
        carHold = { part = chassis, prim = prim, pos = { readVec(prim + O.pos) }, rot = rot }
    end
    local prim = carHold.prim
    if not ui.soft:Get() then
        writeVec(prim + O.pos, unpackv(carHold.pos))
        for i = 1, 9 do memory_write("float", prim + O.rot + (i - 1) * 4, carHold.rot[i]) end
    end
    writeVec(prim + O.vel, 0, 0, 0)
    writeVec(prim + O.ang, 0, 0, 0)
end

local function holdChar(active, hrp)
    if not active then charHold = nil return end
    if charHold and not charHold.part.Parent then charHold = nil end
    if not charHold then
        local prim = readPrim(hrp)
        if not prim then return end
        charHold = { part = hrp, prim = prim, pos = { readVec(prim + O.pos) } }
    end
    writeVec(charHold.prim + O.pos, unpackv(charHold.pos))
    writeVec(charHold.prim + O.vel, 0, 0, 0)
end

local tween = { active = false, gen = 0 }

local function stopTween()
    if not tween.active then return end
    tween.active = false
    tween.gen = tween.gen + 1
    local addr = gravityAddr()
    if addr and tween.gravity then memory_write("float", addr, tween.gravity) end
    local hrp, hum = character()
    local prim = readPrim(hrp)
    if prim then writeVec(prim + O.vel, 0, 0, 0) end
    if hum then hum.PlatformStand = false end
end

local function startTween(target, isProbe)
    verifyOffsets()
    if not O then say("Movement tools aren't available (no offsets)") return end
    stopTween()
    local hrp, hum = character()
    if not hrp then say("Your character hasn't loaded yet") return end
    tween.active = true
    tween.gen = tween.gen + 1
    local gen = tween.gen
    local g, addr = readGravity()
    tween.gravity = g
    if g then memory_write("float", addr, 10) end
    if hum then hum.PlatformStand = true end

    local arrive, decel = isProbe and 5 or 10, isProbe and 30 or 40
    task.spawn(function()
        local started = os.clock()
        while tween.active and tween.gen == gen and os.clock() - started < 60 do
            local rp = character()
            if not rp then break end
            local cur = rp.Position
            local h = len2(target.X - cur.X, target.Z - cur.Z)
            if h < arrive then
                local prim = isProbe and readPrim(rp)
                if prim then writeVec(prim + O.pos, target.X, target.Y, target.Z) end
                say("Arrived", 2)
                break
            end
            local speed = ui.tweenSpeed:Get()
            if h < decel then speed = math.max(speed * h / decel, 12) end
            local dir = (target - cur).Unit
            rp.AssemblyLinearVelocity = Vector3.new(dir.X * speed, dir.Y * speed * ui.tweenHeight:Get(), dir.Z * speed)
            task.wait(1 / 30)
        end
        if tween.gen == gen then stopTween() end
    end)
end

local function goToTornado()
    if tween.active then stopTween() say("Canceled", 2) return end
    local hrp = character()
    if not hrp then say("Your character hasn't loaded yet") return end
    scanTornadoes()
    local me, best, bestDist, nearest = hrp.Position, nil, math.huge, nil
    for _, e in pairs(tornadoes) do
        local p = partPos(e.part)
        if p and (me - p).Magnitude < bestDist then best, bestDist, nearest = p, (me - p).Magnitude, e end
    end
    if not best then say("No tornado found") return end
    local dx, dz = me.X - best.X, me.Z - best.Z
    local h = len2(dx, dz)
    local off = fieldRadius(nearest.part.Size, (stormWinds(nearest.model))) + ui.tweenStop:Get()
    if h == 0 then dx, h = 1, 1 end
    say(string.format("Heading to the tornado (%.0f m)", bestDist * STUD_M))
    startTween(Vector3.new(best.X + dx / h * off, best.Y, best.Z + dz / h * off), false)
end

local function myProbesSorted(me)
    local list = {}
    for _, model in ipairs(myProbeModels()) do
        local part = findProbePart(model)
        local p = partPos(part)
        if p then list[#list + 1] = { pos = p, dist = (me - p).Magnitude, key = model.Address } end
    end
    table.sort(list, function(a, b) return a.dist < b.dist end)
    return list
end

local function goToProbe(rank)
    if tween.active then stopTween() say("Canceled", 2) return end
    local hrp = character()
    if not hrp then say("Your character hasn't loaded yet") return end
    local list = myProbesSorted(hrp.Position)
    if #list == 0 then say("You don't have any probes out") return end
    local item = list[math.min(rank, #list)]
    say(string.format("Heading to probe #%d (%.0f m)", math.min(rank, #list), item.dist * STUD_M))
    startTween(item.pos, true)
end

local function stopPilot(message, land)
    if not pilot.goal then return end
    pilot.goal, flight.v = nil, nil
    if message then say(message) end
    if land then startLanding() end
end

local function startPilot(kind)
    if not (O and mathOk) then say("Autopilot isn't available (no offsets)") return end
    local prim, chassis = carPrim()
    if not prim or not seated(chassis) then say("Sit in your car first") return end
    local from = chassis.Position
    local speed = ui.flySpeed:Get() / STUD_MPH
    local cruise = ui.cruise:Get()
    local lead = S.lead + cruise / 60 + cruise / 25
    local goal
    if kind == "spot" then
        local e = chooseTarget()
        if not e then say("No tornado to fly to") return end
        local state = lock and lock.e == e and tracked(e) and checkSpot(from, speed, lead)
        if state ~= "go" and state ~= "on" then
            local pos = spotFor(e, from, speed, lead + SPOT_SLACK)
            if not pos then say("You can't get ahead of that tornado") return end
            lockSpot(e, pos, os.clock())
        end
        spotTarget = e
        local route, atSpot = riskAt(from, lock.pos, speed, lead, e)
        if route or atSpot then say("Autopilot canceled: wind in the way") return end
        goal, lock.since, lock.arrived = lock.pos, os.clock(), nil
    else
        local list = myProbesSorted(from)
        local item = list[1]
        for _, other in ipairs(list) do
            if probes[other.key] and probes[other.key].kind == "collect" then item = other break end
        end
        if not item then say("You don't have any probes out") return end
        local sx, sz = item.pos.X - from.X, item.pos.Z - from.Z
        local d = len2(sx, sz)
        local route, atSpot = tripRisk(threatsAround(from.X, from.Z), sx, sz, d / speed, lead)
        if route or atSpot then say("Autopilot canceled: wind in the way") return end
        local short = d > 25 and (d - 25) / d or 0
        goal = Vector3.new(from.X + sx * short, item.pos.Y, from.Z + sz * short)
    end
    stopTween()
    flight.v, flight.landing = nil, nil
    pilot.goal, pilot.kind, pilot.started = goal, kind, os.clock()
    pilot.height = math.max(from.Y, goal.Y) + cruise
    say(kind == "spot" and "Autopilot: flying to the probe spot" or "Autopilot: flying to your probe")
end

local function togglePilot(kind)
    if pilot.goal then stopPilot("Autopilot off", not flight.on) else startPilot(kind) end
end

local function toggleHunt()
    local cam = workspace.CurrentCamera
    if not cam then return end
    local lx, lz = cam.CFrame.LookVector.X, cam.CFrame.LookVector.Z
    if len2(lx, lz) < 0.1 then lx, lz = cam.CFrame.UpVector.X, cam.CFrame.UpVector.Z end
    local list = {}
    for key, e in pairs(tornadoes) do
        if e.pos then
            list[#list + 1] = { key = key, dx = e.pos.X - cam.Position.X, dz = e.pos.Z - cam.Position.Z, core = coreOf(e) }
        end
    end
    local seen = aimedAt(list, lx, lz, math.rad(20))
    if seen and seen ~= hunt then
        local e = tornadoes[seen]
        hunt, lock = seen, nil
        say(string.format("Now hunting the tornado you're looking at (%s mph, %.0f m)",
            e.winds and string.format("%.0f", e.winds) or "?", e.dist * STUD_M), 4)
    elseif hunt then
        hunt, lock, spotTarget = nil, nil, nil
        say("Mark removed. Back to the nearest tornado.", 4)
    else
        say("Look at a tornado, then press the key again", 3)
    end
end

local function stepPilot(dt)
    local prim, chassis = carPrim()
    if not prim or not seated(chassis) or os.clock() - pilot.started > 600 then
        stopPilot("Autopilot off", false)
        return
    end
    local ex, ez = pilot.goal.X - chassis.Position.X, pilot.goal.Z - chassis.Position.Z
    if len2(ex, ez) < 10 then
        local manual = flight.on and isrbxactive()
        stopPilot(manual and "Autopilot: arrived, you have control" or "Autopilot: landing", not manual)
        return
    end
    local tx, ty, tz = autoVelocity(ex, pilot.height - chassis.Position.Y, ez, ui.flySpeed:Get() / STUD_MPH)
    steer(prim, chassis, tx, ty, tz, dt, ex, ez)
end

local function coast(dt)
    if pilot.goal then stepPilot(dt) elseif flight.landing then stepLanding(dt) end
end

local prevTween, prevCarFreeze, prevCharFreeze = false, false, false
local prevSpotKey, prevProbeKey, prevHuntKey = false, false, false

local function enabled(key)
    return ui[key]:Get() and ui[key .. "Key"]:Active() and true or false
end

local function runMovement(dt)
    verifyOffsets()
    local hrp = character()

    local freeze = O ~= nil and enabled("freeze")
    holdCar(freeze)
    if freeze ~= prevCarFreeze then
        prevCarFreeze = freeze
        say(freeze and "Car freeze on" or "Car freeze off")
    end

    local freezeChar = O ~= nil and enabled("cfreeze")
    holdChar(freezeChar, hrp)
    if freezeChar ~= prevCharFreeze then
        prevCharFreeze = freezeChar
        say(freezeChar and "Character freeze on" or "Character freeze off")
    end

    local fly = O ~= nil and mathOk and not freeze and enabled("fly")
    if fly ~= flight.on then
        stopPilot(fly and "Autopilot off: you have control" or "Autopilot off: landing", false)
        flight.on, flight.v, flight.landing = fly, nil, nil
        say(fly and "Car fly on" or "Car fly off")
        if not fly and not freeze then startLanding() end
    end

    local huntKey = held(ui.huntKey) == 1
    if huntKey and not prevHuntKey then toggleHunt() end
    prevHuntKey = huntKey

    local autoKeys = ui.autoKeys:Get()
    local spotKey = autoKeys and held(ui.autoSpotKey) == 1
    local probeKey = autoKeys and held(ui.autoProbeKey) == 1
    if spotKey and not prevSpotKey then togglePilot("spot") end
    if probeKey and not prevProbeKey then togglePilot("probe") end
    prevSpotKey, prevProbeKey = spotKey, probeKey

    if freeze then
        flight.landing = nil
        stopPilot("Autopilot off", false)
    end
    local driving = iskeypressed(0x57) or iskeypressed(0x41) or iskeypressed(0x53) or iskeypressed(0x44)
    if pilot.goal and driving and os.clock() - pilot.started > 0.4 then
        stopPilot(fly and "Autopilot off: you have control" or "Autopilot off: landing", not fly)
    end
    if pilot.goal then
        stepPilot(dt)
    elseif fly then
        carFly(dt)
    elseif flight.landing then
        stepLanding(dt)
    end

    if O then
        local flyingNow = fly or flight.landing ~= nil or pilot.goal ~= nil
        if not flyingNow and enabled("boost") then carBoost(dt) end
        if not flyingNow and enabled("brake") then carBrake(dt) end
        if hrp and enabled("cboost") then charBoost(dt, hrp) end
    end

    local want = enabled("tween")
    if want and not prevTween then goToTornado() end
    prevTween = want
end

local function rescan()
    for key, e in pairs(tornadoes) do drop(e) tornadoes[key] = nil end
    for key, e in pairs(probes) do drop(e) probes[key] = nil end
    scanTornadoes()
    scanProbes()
    local n = 0
    for _ in pairs(tornadoes) do n = n + 1 end
    say("Rescan done, found " .. n .. " tornado(es)")
end

local function printTornadoes(out)
    scanTornadoes()
    local n = 0
    for _, e in pairs(tornadoes) do
        n = n + 1
        local p = partPos(e.part)
        local winds, config, parts = stormWinds(e.model)
        out(string.format("[Storm Tracker] %s at %s | winds %s (configs.winds=%s, wind parts max=%s)",
            e.model.Name,
            p and string.format("%.0f, %.0f, %.0f", p.X, p.Y, p.Z) or "?",
            tostring(winds or "not found"), tostring(config), tostring(parts)))
        out(string.format("    size %.0f x %.0f studs, estimated wind field %.0f studs, moving at %.0f studs/s",
            e.size.X, e.size.Z, fieldRadius(e.size, winds), len2(e.vx, e.vz)))
        local folder = e.model:FindFirstChild("wind")
        for _, part in ipairs(folder and folder:GetChildren() or {}) do
            if part:IsA("BasePart") then
                out(string.format("    wind part %s: winds=%s size %.0f x %.0f", part.Name,
                    tostring(part:GetAttribute("winds")), part.Size.X, part.Size.Z))
            end
        end
        if not winds then describe(e.model, out) end
    end
    return n
end

local function printProbes(out)
    local hrp = character()
    if not hrp then out("[Storm Tracker] Your character hasn't loaded, can't list probes") return nil end
    local list = myProbesSorted(hrp.Position)
    out(string.format("[Storm Tracker] Found %d probe(s) for user %s", #list, myUserId))
    for i, item in ipairs(list) do
        out(string.format("  #%d %.0f m | %.0f, %.0f, %.0f", i, item.dist * STUD_M, item.pos.X, item.pos.Y, item.pos.Z))
    end
    return #list
end

local function listTornadoes()
    say(printTornadoes(print) .. " tornado(es) listed in the console")
end

local function listProbes()
    local n = printProbes(print)
    say(n and n .. " probe(s) listed in the console" or "Your character hasn't loaded yet")
end

local function diagnostics()
    local lines = {}
    local function out(line)
        lines[#lines + 1] = line
        print(line)
    end
    local function section(name, report)
        local ok, err = pcall(report)
        if not ok then out(name .. ": ERROR " .. tostring(err)) end
    end

    out("[Storm Tracker] ===== Diagnostics (copy everything below) =====")
    section("script", function()
        out("offsets: " .. (offsetsVersion and "loaded for " .. offsetsVersion .. " | " .. offsetsState or "unavailable"))
        out(string.format("math self-test: %s | about %.0f fps", mathOk and "ok" or tostring(mathErr), 1 / frameTime))
        out(string.format("api: memory_read=%s memory_write=%s WorldToScreen=%s iskeypressed=%s writefile=%s setclipboard=%s",
            type(memory_read), type(memory_write), type(WorldToScreen), type(iskeypressed), type(writefile), type(setclipboard)))
    end)
    section("camera", function()
        local cam = workspace.CurrentCamera
        if not cam then out("camera: not found") return end
        out(string.format("camera: %.0f x %.0f, field of view %.0f", cam.ViewportSize.X, cam.ViewportSize.Y, cam.FieldOfView))
    end)
    section("character", function()
        local p = partPos((character()))
        out(p and string.format("character: at %.0f, %.0f, %.0f", p.X, p.Y, p.Z) or "character: not found")
    end)
    section("car", function()
        car.retry = nil
        local chassis = findChassis()
        if not chassis then
            local model = child(workspace, "player_related", "cars", myUserId)
            out("car: not found (player_related.cars." .. myUserId .. (model and " has no chassis part)" or " is missing)"))
            return
        end
        local p = chassis.Position
        out(string.format("car: found at %.0f, %.0f, %.0f", p.X, p.Y, p.Z))
        local offsets = O or pendingOffsets
        if not offsets then out("offsets check: not possible, no offsets") return end
        local match, x, y, z = positionThrough(offsets, chassis)
        if type(x) ~= "number" then out("offsets check: not possible, no primitive pointer") return end
        out(string.format("offsets check: %s (memory reads %.0f, %.0f, %.0f)",
            match and "OK" or "MISMATCH, don't use the movement tools", x, y, z))
        local vx, vy, vz = readVec(memory_read("uintptr_t", chassis.Address + offsets.prim) + offsets.vel)
        out(string.format("velocity read: %.1f, %.1f, %.1f", vx, vy, vz))
    end)
    section("gravity", function()
        local g = readGravity()
        out("gravity: " .. (gravityRejected and "doesn't match the game, not used" or g and tostring(g) or "unreadable"))
    end)
    section("tornadoes", function()
        if not child(workspace, "storm_related", "storms") then out("storm_related.storms: missing") end
        out(printTornadoes(out) .. " tornado(es)")
    end)
    section("probes", function()
        if not child(workspace, "player_related", "probes") then out("player_related.probes: missing") end
        printProbes(out)
    end)
    out("[Storm Tracker] ===== End of diagnostics =====")

    local text = table.concat(lines, "\n")
    local path = Library.ConfigFolder .. "/diagnostics.txt"
    local saved = pcall(writefile, path, text)
    local copied = pcall(setclipboard, text)
    say("Diagnostics printed to the console" .. (copied and ", copied to clipboard" or "") .. (saved and " and saved to " .. path or ""), 8)
end

local cleanup

Library.ConfigFolder = "gamesense/StormTracker"
pcall(function()
    if not isfolder(Library.ConfigFolder) then makefolder(Library.ConfigFolder) end
end)

local function Box(tab, name, column, row, rows)
    return tab:Section({ Name = name, Grid = { column, 12, row, rows } })
end

local function Check(section, key, name, default, color)
    ui[key] = section:Toggle({ Name = name, Flag = "st_" .. key, Default = default })
    if color then ui[key .. "Color"] = ui[key]:ColorPicker({ Flag = "st_" .. key .. "_color", Default = color }) end
end

local function Key(key, mode, vk)
    ui[key .. "Key"] = ui[key]:Keybind({ Flag = "st_" .. key .. "_key", Mode = mode, Default = vk })
end

local function Slide(section, key, name, min, max, default, ending, decimal)
    ui[key] = section:Slider({
        Name = name, Flag = "st_" .. key, Min = min, Max = max, Default = default, Ending = ending, Decimal = decimal,
    })
end

local Window = Library:Window({ CloseBind = 0x70 })
local Visuals = Window:CreateTab({ Icon = "visuals", Name = "VISUALS" })
local Movement = Window:CreateTab({ Icon = "misc", Name = "MOVEMENT" })
local Config = Window:CreateTab({ Icon = "config", Name = "CONFIG" })
Window:SetTab(1)

do
    local T = Box(Visuals, "Tornado ESP", 0, 0, 24)
    Check(T, "esp", "Enabled", true)
    Check(T, "box", "Bounding box", true, Color3.new(1, 0, 0))
    Check(T, "info", "Distance, wind and closest pass", true, Color3.new(1, 0.35, 0.35))
    Check(T, "path", "Predicted path", true, Color3.new(1, 1, 0))
    Check(T, "arrow", "Off-screen arrow", true, Color3.new(1, 0.5, 0))
    Check(T, "spot", "Probe spot", true, Color3.new(0, 1, 1))
    Slide(T, "range", "Max distance", 100, 50000, 10000, "m")
    Slide(T, "horizon", "Path length", 10, 60, 30, "s")
    Slide(T, "drive", "Your driving speed", 20, 200, 70, "mph")
    Slide(T, "lead", "Time you need outside the car", 0, 30, 10, "s")
    Check(T, "strongFirst", "Pick the strongest tornado (off: nearest)", false)
    Slide(T, "minWinds", "Ignore tornadoes weaker than", 0, 300, 0, "mph")
    ui.huntKey = T:Label({ Message = "Mark the tornado you're looking at" })
        :Keybind({ Flag = "st_hunt", Mode = "On hotkey", Default = 0x48 })

    local A = Box(Visuals, "Wind field", 12, 0, 7)
    Check(A, "ring", "Wind field ring", true, Color3.new(1, 0.3, 0.1))
    Slide(A, "margin", "Wind field margin", 0, 600, 85, "m")
    Check(A, "warn", "Wind warnings", true)
    Slide(A, "warnTime", "Warn this far ahead", 5, 60, 30, "s")
    Check(A, "escape", "Escape arrow", true)

    local R = Box(Visuals, "Radar", 12, 7, 8)
    Check(R, "radar", "Radar", true)
    Slide(R, "radarRange", "Radar range", 200, 10000, 1500, "m")
    Slide(R, "radarSize", "Radar size", 60, 250, 110, "px")
    Slide(R, "radarX", "Horizontal position", 0, 100, 90, "%")
    Slide(R, "radarY", "Vertical position", 0, 100, 22, "%")

    local E = Box(Visuals, "Extras", 12, 15, 9)
    Check(E, "probe", "Probe monitor", true, Color3.new(0, 1, 1))
    Slide(E, "reach", "Extra probe range", 0, 200, 0, "m")
    Check(E, "car", "Car marker", false, Color3.new(1, 1, 1))
    Check(E, "hud", "Speed HUD", false)
    E:Toggle({
        Name = "FPS meter (watermark)", Flag = "st_fps", Default = true,
        Callback = function(value) Library:ToggleWatermark(value) end,
    })
    E:Label({ Message = "Fullbright: set Custom Time to 12.00" })
end

do
    local C = Box(Movement, "Car (while seated)", 0, 0, 12)
    Check(C, "boost", "Car boost", false)
    Key("boost", "On hotkey", 0x05)
    Slide(C, "boostForce", "Boost force", 5000, 500000, 50000)
    Slide(C, "latDamp", "Wind resistance", 0, 1, 0.5, "", 0.05)
    Check(C, "brake", "Super brake", false)
    Key("brake", "On hotkey", 0x58)
    Slide(C, "brakeForce", "Brake force", 100, 100000, 5000)

    local Y = Box(Movement, "Car fly (WASD + camera)", 0, 12, 7)
    Check(Y, "fly", "Car fly", false)
    Key("fly", "Toggle", 0x56)
    Slide(Y, "flySpeed", "Fly speed", 20, 300, 80, "mph")
    ui.flyUpKey = Y:Label({ Message = "Fly up" }):Keybind({ Flag = "st_flyUp", Mode = "On hotkey", Default = 0x52 })
    ui.flyDownKey = Y:Label({ Message = "Fly down" }):Keybind({ Flag = "st_flyDown", Mode = "On hotkey", Default = 0x43 })
    Y:Label({ Message = "Hold the boost key to fly 2.5x faster" })

    local P = Box(Movement, "On foot", 0, 19, 5)
    Check(P, "cboost", "Character boost", false)
    Key("cboost", "On hotkey", 0x47)
    Slide(P, "cboostForce", "Boost force", 5000, 200000, 30000)

    local F = Box(Movement, "Anti-sling", 12, 0, 6)
    Check(F, "freeze", "Car freeze", false)
    Key("freeze", "Toggle", 0x4B)
    Check(F, "soft", "Soft mode (only stops movement)", false)
    Check(F, "cfreeze", "Character freeze", false)
    Key("cfreeze", "Toggle", 0x4C)

    local H = Box(Movement, "Autopilot (car fly)", 12, 6, 6)
    Check(H, "autoKeys", "Autopilot keys (P / J)", false)
    ui.autoSpotKey = H:Label({ Message = "Fly to probe spot" }):Keybind({ Flag = "st_autoSpot", Mode = "On hotkey", Default = 0x50 })
    ui.autoProbeKey = H:Label({ Message = "Fly to my probe" }):Keybind({ Flag = "st_autoProbe", Mode = "On hotkey", Default = 0x4A })
    Slide(H, "cruise", "Cruise height", 30, 600, 150, "st")
    H:Label({ Message = "Uses your fly speed. WASD cancels." })

    local G = Box(Movement, "Travel", 12, 12, 12)
    Check(G, "tween", "Go to tornado with a key", false)
    Key("tween", "On hotkey", 0x54)
    Slide(G, "tweenSpeed", "Speed", 50, 500, 120, "st/s")
    Slide(G, "tweenHeight", "Height multiplier", 0.1, 2, 0.5, "", 0.1)
    Slide(G, "tweenStop", "Stop distance from the wind", 10, 200, 30, "st")
    G:Button({ Name = "Go to nearest tornado", Callback = function() goToTornado() end })
    for rank = 1, 3 do
        G:Button({ Name = "Go to probe #" .. rank, Callback = function() goToProbe(rank) end })
    end
end

do
    Box(Config, "Presets", 0, 0, 24):ConfigPanel({ Flag = "st_config" })

    local M = Box(Config, "Menu", 12, 0, 12)
    local menuKey = M:Label({ Message = "Menu key" }):Keybind({
        Flag = "st_menu_key", Default = 0x70, UseMode = false,
        Callback = function(value) Library.UI.CloseBind = value end,
    })
    menuKey.NoConfig = true
    M:Label({ Message = "Menu color" }):ColorPicker({
        Flag = "st_menu_color", Default = Library.Theme.Default.Accent,
        Callback = function(color) Library:UpdateColor("Accent", color) end,
    })
    M:Button({ Name = "Unload", Confirmation = true, Callback = function() cleanup() end })

    local D = Box(Config, "Debug", 12, 12, 12)
    D:Button({ Name = "Rescan", Callback = rescan })
    D:Button({ Name = "List tornadoes (console)", Callback = listTornadoes })
    D:Button({ Name = "List probes (console)", Callback = listProbes })
    D:Button({ Name = "Diagnostics (console)", Callback = function() diagnostics() end })
end

local alive, conns, lastErr = true, {}, nil

local function guard(tag, fn, arg)
    local ok, err = pcall(fn, arg)
    if not ok and err ~= lastErr then
        lastErr = err
        print("[Storm Tracker] " .. tag .. ": " .. tostring(err))
    end
end

cleanup = function()
    if not alive then return end
    alive = false
    _G.StormTrackerCleanup = nil
    for _, c in ipairs(conns) do c:Disconnect() end
    pcall(stopTween)
    pcall(stopFly)
    carHold, charHold = nil, nil
    for _, e in pairs(tornadoes) do drop(e) end
    for _, e in pairs(probes) do drop(e) end
    tornadoes, probes = {}, {}
    destroy(extra.objs)
    destroy(radar.objs)
    Library:Unload()
end
_G.StormTrackerCleanup = cleanup

Library:Init()
readSettings()

local lastFrame = os.clock()
conns[1] = RunService.RenderStepped:Connect(function()
    local now = os.clock()
    local dt = math.min(0.1, now - lastFrame)
    lastFrame = now
    frameTime = frameTime + (dt - frameTime) * 0.05
    if not alive then return end
    if not isrbxactive() then
        guard("hide", hideAll)
        guard("movement", coast, dt)
        return
    end
    guard("movement", runMovement, dt)
    guard("esp", renderEsp, dt)
end)

conns[2] = RunService.Heartbeat:Connect(function()
    if alive and carHold and ui.soft:Get() and isrbxactive() then
        writeVec(carHold.prim + O.vel, 0, 0, 0)
        writeVec(carHold.prim + O.ang, 0, 0, 0)
    end
end)

task.spawn(function()
    local lastScan = 0
    while alive and Library.Running do
        guard("data", function()
            readSettings()
            local now = os.clock()
            if now - lastScan >= SCAN_EVERY then
                lastScan = now
                scanTornadoes()
                if S.probe then scanProbes() end
                if S.car or S.radar then findChassis() end
            end
            updateData(now)
        end)
        task.wait(DATA_EVERY)
    end
    cleanup()
end)

print("[Storm Tracker] Loaded. Press F1 to open the menu.")
