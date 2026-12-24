-- Kaze Crash: bends the real vertices of cars and barriers when something is hit.
-- CPU only: no custom shader, no change to the game's own files. Everything is put back on restart.

local abs, min, max, sqrt, sin, floor = math.abs, math.min, math.max, math.sqrt, math.sin, math.floor
local sim = ac.getSim()

local ini = ac.INIConfig.load(__dirname .. '/settings.ini', ac.INIFormat.Default)
local cfg = {
  force = ini:get('CRASH', 'FORCE', 1),
  car = ini:get('CRASH', 'CAR', 1) ~= 0,
  track = ini:get('CRASH', 'TRACK', 1) ~= 0,
  parts = ini:get('CRASH', 'PARTS', 1) ~= 0,
  phys = ini:get('CRASH', 'PHYS', 1) ~= 0,
  light = true,
}

local QUIET, URGENT = 0.003, 0.011   -- seconds of work allowed per frame: loading, crash
local MIN_HIT = 1.6       -- m/s lost along the push before anything bends
local TYRES = 35          -- m/s2: what tyres, brakes and downforce can do alone. Only what exceeds it is a shock
local MAX_CARS = 8
local status = 'Roule, je surveille.'
local VERSION = 2.0
local TESTS = 2.0         -- raised only when something new has to be tried out on the player's machine
local jobs = {}

local function say(text) ac.log('KazeCrash: ' .. text) end

----------------------------------------------------------------------------------------------------
-- Safety net: before bending anything, a note is left on disk. If the game dies, the note is still
-- there at the next start, and the part that was at work stays off.

local NOTE = __dirname .. '/pending.txt'
local noted, noteAge = nil, 0
local function begin(part, soft)                      -- soft: whatever is already noted will do
  noteAge = 0
  if soft and noted then return end
  if noted == part then return end
  noted = part
  pcall(io.save, NOTE, part)
end
local function clearNote()
  if not noted then return end
  noted = nil
  pcall(io.deleteFile, NOTE)
end

local function save(key, value) ini:setAndSave('CRASH', key, value) end
local test = { on = false, age = 0, share = 0, goal = 0, after = 0, total = max(6, min(40, tonumber(ini:get('CRASH', 'TEST_TIME', 13)) or 13)) }

do
  local ok, left = pcall(io.load, NOTE)
  if ok and left and #left > 0 then
    local name = ({ car = 'La tôle', track = 'Les barrières', parts = "L'arrachage des pièces", phys = 'La physique des dégâts', light = 'La coupure des phares' })[left] or 'La tôle'
    save('BLOCKED_' .. (left == 'track' and 'TRACK' or left == 'parts' and 'PARTS' or left == 'phys' and 'PHYS' or left == 'light' and 'LIGHT' or 'CAR'), VERSION)
    status = name .. ' : coupé, le jeu a planté pendant ce calcul.'
    say('the game died while working on: ' .. left .. ', this part is now off')
    pcall(io.deleteFile, NOTE)
  end
  -- 1.1 switched the user's own setting off instead: undo that once
  if ini:get('CRASH', 'TESTED', 0) == 1.1 then
    cfg.car, cfg.track = true, true
    save('CAR', 1) save('TRACK', 1)
  end
  if (left == 'car') or ini:get('CRASH', 'BLOCKED_CAR', 0) == VERSION then cfg.car = false end
  if (left == 'track') or ini:get('CRASH', 'BLOCKED_TRACK', 0) == VERSION then cfg.track = false end
  if (left == 'parts') or ini:get('CRASH', 'BLOCKED_PARTS', 0) == VERSION then cfg.parts = false end
  if (left == 'phys') or ini:get('CRASH', 'BLOCKED_PHYS', 0) == VERSION then cfg.phys = false end
  if (left == 'light') or ini:get('CRASH', 'BLOCKED_LIGHT', 0) == VERSION then cfg.light = false end
end

----------------------------------------------------------------------------------------------------
-- Work queue: heavy steps are coroutines that give the frame back when their time is up.

local deadline = 0
local function breathe()
  if os.preciseClock() > deadline then coroutine.yield() end
end

local function queue(name, fn, first)
  local job = { name = name, co = coroutine.create(fn), turns = 0 }
  if first then
    local at = 1
    while jobs[at] and jobs[at].name == name do at = at + 1 end
    table.insert(jobs, at, job)
  else jobs[#jobs + 1] = job end
end

local still = false                                  -- the player's car is not moving: loading may take more of the frame
local function runJobs()
  if #jobs == 0 then return end
  local head = jobs[1]
  head.turns = head.turns + 1
  deadline = os.preciseClock() + (test.on and 0.02 or head.name == 'loading' and (still and 0.007 or QUIET)
    or head.name == 'car' and head.turns < 6 and 0.015 or URGENT)
  while #jobs > 0 and os.preciseClock() < deadline do
    local job = jobs[1]
    local ok, ask = coroutine.resume(job.co, job.answer)
    job.answer = nil
    local over = false
    if not ok then
      say(job.name .. ' failed: ' .. tostring(ask))
      over = true
    elseif coroutine.status(job.co) == 'dead' then
      over = true
    elseif type(ask) == 'function' then              -- a question only the main loop can put to the game
      local good, value = pcall(ask)
      if good then job.answer = value else say('question failed: ' .. tostring(value)) end
    else
      return
    end
    if over then for i = 1, #jobs do if jobs[i] == job then table.remove(jobs, i) break end end end
  end
end

----------------------------------------------------------------------------------------------------
-- The dent: a displacement that depends only on the position of a point. Two panels that touch are
-- therefore moved the same way and never open a gap.

local function smooth(a, b, x)
  local t = max(0, min(1, (x - a) / (b - a)))
  return t * t * (3 - 2 * t)
end

-- A folded sheet: straight faces, rounded ridges
local function fold(x)
  x = x * 0.1591549
  x = 4 * abs(x - floor(x) - 0.5) - 1
  return x * (1.4 - 0.4 * x * x)
end

-- d.n: unit push direction, d.c: contact point, d.s0: outermost depth, d.D: crush depth,
-- d.L: crush zone length, d.r0/r1: radius of full effect / no effect, d.fold: bonnet fold, d.wrinkle
-- d.ground: height under which nothing moves (barriers), d.back: how far behind the face it acts
local function dent(d, x, y, z)
  local rx, ry, rz = x - d.cx, y - d.cy, z - d.cz
  local a = rx * d.nx + ry * d.ny + rz * d.nz
  local lx, ly, lz = rx - a * d.nx, ry - a * d.ny, rz - a * d.nz
  local r = sqrt(lx * lx + ly * ly + lz * lz)
  if r >= d.r1 then return 0, 0, 0 end
  local t = a - d.s0
  if t >= d.L then return 0, 0, 0 end
  local w = 1 - smooth(d.r0, d.r1, r)
  if d.base then w = w * smooth(d.base + 0.03, d.base + d.rise, y) end
  if w <= 0 then return 0, 0, 0 end
  if d.hubs then                                     -- wheels and suspension hold the metal back
    for i = 1, #d.hubs do
      local hub = d.hubs[i]
      local hx, hz = x - hub.x, z - hub.z
      local q = (hx * hx + hz * hz) / 0.3
      if q < 1 then w = w * (1 - 0.5 * (1 - q) * (1 - q)) end
    end
  end

  local u = max(0, t / d.L)
  local f = (1 - u) * (1 - u)
  local soft = d.calm or 1                           -- glass follows the metal but does not ripple
  local p1, p2, p3 = d.p1, d.p2, d.p3
  local n1 = fold(5.1 * x + 2.3 * y + 1.3 * z + p1) * 0.6 + fold(6.7 * z - 3.1 * y + p2) * 0.4
  local n2 = fold(7.3 * z + 3.7 * x + p2) * 0.6 + fold(8.9 * y - 4.1 * x + p3) * 0.4
  local n3 = fold(23 * x + 11 * y + p3) * 0.5 + fold(27 * y - 17 * z + 9 * x + p1) * 0.5

  local D = d.D * w
  local buckle = 4 * u * (1 - u)
  local fine = d.wrinkle * w * soft * (f + 0.7 * buckle) * n3
  local push = D * f * (1 + 0.16 * soft * n1) + fine
  local flat = 0.94 * D - t                          -- nothing stays in front of the wall
  if push < flat then push = flat + 0.35 * fine end
  local side = D * soft * (0.06 * f + 0.17 * buckle) * n2
  local up = D * soft * (0.04 * f + 0.09 * buckle) * n1
  if d.fold then
    local s = buckle * buckle
    up = up + D * 0.36 * s * smooth(0.45, 0.85, y) * (0.8 + 0.2 * n2)
  end
  up = up + 0.4 * fine
  if d.floor and y + up < d.floor then up = max(up, min(0, d.floor - y)) end
  return push * d.nx + side * d.tx, push * d.ny + up, push * d.nz + side * d.tz
end

-- The rest of the body is not a rigid box: the shell gives way as a whole. The end that was hit leans, droops and
-- twists, the middle bows around a side impact, the roof creases, and every panel loses its perfect shape.
-- Like the dent, this only depends on where a point is, so panels keep touching each other.
local function sway(d, x, y, z)
  local dx, dy, dz = 0, 0, 0
  local ends = d.ends                                -- 1: the front was hit, -1: the back, 0: a side
  if ends ~= 0 then
    local s = (z * ends - d.zp) / d.zl               -- 0 at the bulkhead, 1 at the bumper
    if s > 0 then
      local k = s * s * (1.5 - 0.5 * s)
      dx = d.yaw * k - d.twist * s * (y - 0.45)
      dy = d.pitch * k + d.twist * s * x
    end
    local u = (z * ends + d.zb) / (d.zp + d.zb)      -- the cabin gets shorter: 0 at the far axle, 1 at the bulkhead
    if u > 0 then
      if u > 1 then u = 1 end
      dz = -ends * d.squash * u * u
    end
  else
    local t = (z - d.cz) / 1.05
    local b = 1 / (1 + t * t)
    b = b * b
    local w = 0.5 - 0.5 * x * d.nx / d.W             -- 1 on the side that was hit, 0 on the other one
    if w > 1 then w = 1 elseif w < 0 then w = 0 end
    dx = d.bow * b * (0.4 + 0.6 * w)
    local e = (abs(z - d.cz) - 1.2) / 1.1            -- both ends come the other way: the car wraps around
    if e > 0 then
      if e > 1 then e = 1 end
      dx = dx - 0.4 * d.bow * e * e
    end
    dy = d.twist * x * b
  end
  local r = (y - 0.68 * d.H) / (0.26 * d.H)
  if r > 0 then
    if r > 1 then r = 1 end
    local t = ends ~= 0 and abs(z - d.rz) / 0.36 or abs(x - d.rx) / 0.32
    if t < 1 then dy = dy + d.roof * r * (1 - t) * (1 - t) * (1 + 0.7 * t) end
  end
  local ax, ay, az = x - d.cx, y - d.cy, z - d.cz
  local near = 0.3 + 0.7 / (1 + (ax * ax + ay * ay + az * az) * 0.45)
  local q = d.warp * near * (d.calm or 1)
  local wide = x / d.W
  dx = dx + q * wide * (0.65 * fold(4.3 * z + 2.7 * y + d.p1) + 0.35 * fold(11.4 * z - 6.1 * y + d.p3))
  dy = dy + q * (y > 0.45 and 1 or 0.35) * (0.65 * fold(4.7 * z + 3.9 * x + d.p2) + 0.35 * fold(10.3 * x + 8.8 * z + d.p1))
  dz = dz + 0.5 * q * fold(5.2 * y + 3.1 * x + d.p3)
  -- wheels and what they are bolted to hold the shell in place
  local hubs = d.hubs
  for i = 1, #hubs do
    local hub = hubs[i]
    local hx, hy, hz = x - hub.x, y - hub.y, z - hub.z
    local k = (hx * hx + hy * hy * 0.5 + hz * hz) / 0.4
    if k < 1 then
      k = 1 - 0.7 * (1 - k) * (1 - k)
      dx, dy, dz = dx * k, dy * k, dz * k
    end
  end
  return dx, dy, dz
end

local function field(d, x, y, z)
  local dx, dy, dz = dent(d, x, y, z)
  if d.ends then
    local a, b, c = sway(d, x, y, z)
    dx, dy, dz = dx + a, dy + b, dz + c
    if y + dy < 0.07 and y > 0 then dy = max(dy, min(0, 0.07 - y)) end
  end
  return dx, dy, dz
end

-- Moves one vertex (in place) and turns its normal with the metal. Returns true if it moved.
local EPS = 0.012
local function bend(d, v, m, rest, cap)
  local p = v.pos
  local x, y, z = p.x, p.y, p.z
  if m then
    x, y, z = p.x * m[0] + p.y * m[3] + p.z * m[6] + m[9], p.x * m[1] + p.y * m[4] + p.z * m[7] + m[10],
      p.x * m[2] + p.y * m[5] + p.z * m[8] + m[11]
  end
  local dx, dy, dz = field(d, x, y, z)
  if abs(dx) + abs(dy) + abs(dz) < 1e-5 then return false end

  -- normal: two tangents follow the dent, their cross product is the new normal
  local n = v.normal
  local nx, ny, nz = n.x, n.y, n.z
  if m then
    nx, ny, nz = n.x * m[0] + n.y * m[3] + n.z * m[6], n.x * m[1] + n.y * m[4] + n.z * m[7],
      n.x * m[2] + n.y * m[5] + n.z * m[8]
  end
  local nl = sqrt(nx * nx + ny * ny + nz * nz)       -- the length is kept: the game may store data in it
  if nl > 1e-6 then
    local ax, ay, az = nx / nl, ny / nl, nz / nl
    local ux, uy, uz
    if abs(ay) < 0.9 then ux, uy, uz = az, 0, -ax else ux, uy, uz = 0, -az, ay end
    local ul = sqrt(ux * ux + uy * uy + uz * uz)
    ux, uy, uz = ux / ul, uy / ul, uz / ul
    local wx, wy, wz = ay * uz - az * uy, az * ux - ax * uz, ax * uy - ay * ux
    local e1x, e1y, e1z = field(d, x + ux * EPS, y + uy * EPS, z + uz * EPS)
    local e2x, e2y, e2z = field(d, x + wx * EPS, y + wy * EPS, z + wz * EPS)
    local t1x, t1y, t1z = ux + (e1x - dx) / EPS, uy + (e1y - dy) / EPS, uz + (e1z - dz) / EPS
    local t2x, t2y, t2z = wx + (e2x - dx) / EPS, wy + (e2y - dy) / EPS, wz + (e2z - dz) / EPS
    local cx, cy, cz = t1y * t2z - t1z * t2y, t1z * t2x - t1x * t2z, t1x * t2y - t1y * t2x
    local cl = sqrt(cx * cx + cy * cy + cz * cz)
    if cl > 1e-6 then
      cx, cy, cz = cx / cl * nl, cy / cl * nl, cz / cl * nl
      if m then
        cx, cy, cz = cx * m[0] + cy * m[1] + cz * m[2], cx * m[3] + cy * m[4] + cz * m[5], cx * m[6] + cy * m[7] + cz * m[8]
      end
      n.x, n.y, n.z = cx, cy, cz
    end
  end

  if m then
    dx, dy, dz = dx * m[0] + dy * m[1] + dz * m[2], dx * m[3] + dy * m[4] + dz * m[5], dx * m[6] + dy * m[7] + dz * m[8]
  end
  if rest then                                       -- repeated hits can't pull a panel to infinity
    local q = rest.pos
    local ox, oy, oz = p.x + dx - q.x, p.y + dy - q.y, p.z + dz - q.z
    local o = sqrt(ox * ox + oy * oy + oz * oz)
    if o > cap then
      local k = cap / o
      p.x, p.y, p.z = q.x + ox * k, q.y + oy * k, q.z + oz * k
      return true
    end
  end
  p.x, p.y, p.z = p.x + dx, p.y + dy, p.z + dz
  return true
end

-- The loops that go through thousands of vertices: nothing but arithmetic, so the just-in-time compiler may have them
local function bendRange(d, raw, rest, m, from, to, cap)
  local moved = 0
  if rest then
    for i = from, to do if bend(d, raw[i], m, rest[i], cap) then moved = moved + 1 end end
  else
    for i = from, to do if bend(d, raw[i], m) then moved = moved + 1 end end
  end
  return moved
end

local function copyVertices(to, from, count)
  for i = 0, count - 1 do to[i] = from[i] end
end

local function phases(d)
  d.p1, d.p2, d.p3 = math.random() * 6.28, math.random() * 6.28, math.random() * 6.28
end

-- 3x4 row-vector matrix as plain doubles (rotation rows, then translation)
local function plain(mat)
  local m = {}
  m[0], m[1], m[2] = mat.row1.x, mat.row1.y, mat.row1.z
  m[3], m[4], m[5] = mat.row2.x, mat.row2.y, mat.row2.z
  m[6], m[7], m[8] = mat.row3.x, mat.row3.y, mat.row3.z
  m[9], m[10], m[11] = mat.row4.x, mat.row4.y, mat.row4.z
  return m
end

----------------------------------------------------------------------------------------------------
-- Cars

local cars = {}
local loaded = 0

-- Are these two references the same mesh? The engine counts what both hold together: one, if they are
local function same(a, b) return a:countMatches(b) == 1 end

local MOVING = { '^WHEEL', '^SUSP', '^DISC', '^RIM_', '^HUB', '^STEER', '^ARROW', '^DRIVER', '^RT_', '^AC_', '^COLLIDER' }
local function moves(ref)
  local node = ref
  for _ = 1, 8 do
    local name = (node:name() or ''):upper()
    for i = 1, #MOVING do if name:find(MOVING[i]) then return true end end
    if name:find('^BODYTR') then return false end
    node = node:getParent()
    if not node or #node == 0 then return false end
  end
  return false
end

-- Meshes the game shows and hides by itself: a copy of them would always be visible
local listParts
local function hiddenByGame(ref)
  local node = ref
  for _ = 1, 6 do
    local name = (node:name() or ''):upper()
    if name:find('DAMAGE') or name:find('COCKPIT_LR') or name:find('BLUR') then return true end
    node = node:getParent()
    if not node or #node == 0 then return false end
  end
  return false
end

local function loadCar(index)
  local c = cars[index]
  if c.state then return end
  if loaded >= MAX_CARS then c.state = 'off' return end
  loaded = loaded + 1
  c.state = 'loading'
  c.meshes = {}
  local names = {}
  local root = ac.findNodes('carRoot:' .. index)
  local body = root:findNodes('BODYTR')
  if #body == 0 then body = root end
  local all = body:findMeshes('?')
  local total = 0
  for i = 1, #all do
    local ref = all:at(i)
    if not moves(ref) then
      local verts = ref:getVertices()
      local count = verts and verts:size() or 0
      if count > 2 then
        local parent = ref:getParent():getWorldTransformationRaw()
        local base = body:getWorldTransformationRaw()
        local rel = parent and base and plain(parent:mul(base:inverse())) or nil
        local box = { 1e9, 1e9, 1e9, -1e9, -1e9, -1e9 }
        for k = 0, count - 1 do
          local p = verts.raw[k].pos
          local x, y, z = p.x, p.y, p.z
          if rel then
            x, y, z = p.x * rel[0] + p.y * rel[3] + p.z * rel[6] + rel[9], p.x * rel[1] + p.y * rel[4] + p.z * rel[7] + rel[10],
              p.x * rel[2] + p.y * rel[5] + p.z * rel[8] + rel[11]
          end
          box[1], box[2], box[3] = min(box[1], x), min(box[2], y), min(box[3], z)
          box[4], box[5], box[6] = max(box[4], x), max(box[5], y), max(box[6], z)
        end
        local name = ref:name() or ''
        names[name] = (names[name] or 0) + 1
        c.meshes[#c.meshes + 1] = { box = box, name = name, lod = names[name], keep = hiddenByGame(ref), ref = ref, verts = verts, count = count, m = rel, solid = not ref:isTransparent() }
        total = total + count
      end
    end
    breathe()
  end
  c.vertices = total
  c.wheels = {}
  for _, id in ipairs({ 'LF', 'RF', 'LR', 'RR' }) do
    local node = root:findNodes('WHEEL_' .. id)
    local at = #node > 0 and node:getWorldTransformationRaw()
    local base = body:getWorldTransformationRaw()
    if at and base then
      local m = plain(at:mul(base:inverse()))
      local wheel = { x = m[9], y = m[10], z = m[11], id = id, meshes = {} }
      local list, inside = node:findMeshes('?'), at:inverse()
      for i = 1, #list do
        local ref = list:at(i)
        local verts = ref:getVertices()
        if verts and verts:size() > 2 then
          wheel.meshes[#wheel.meshes + 1] = { ref = ref, verts = verts, count = verts:size(),
            m = plain(ref:getParent():getWorldTransformationRaw():mul(inside)) }
        end
      end
      if abs(wheel.x) > 0.3 and abs(wheel.x) < 1.6 then c.wheels[#c.wheels + 1] = wheel end
    end
    breathe()
  end
  c.root, c.body, c.folded = root, body, {}
  listParts(c)
  c.state = total > 0 and 'ready' or 'off'
  say(string.format('car %d: %d meshes, %d vertices', index, #c.meshes, total))
end

-- A second, untouched copy of a mesh. Asked from the engine: copying the first one with the list's own
-- clone() is where the game died in 1.0 and 1.1.
local function ref_copy(mesh)
  local copy = mesh.ref:getVertices()
  if not copy or copy:size() ~= mesh.count then error('no second copy of ' .. tostring(mesh.ref:name())) end
  return copy
end

-- Wheels spin, so they may only move along their axle: pushed in, and buckled (they wobble when rolling)
local function bendWheels(c, d)
  for _, wheel in ipairs(c.wheels) do
    local dx, _, dz = dent(d, wheel.x + (wheel.x > 0 and 0.12 or -0.12), wheel.y, wheel.z)
    local hit = sqrt(dx * dx + dz * dz)
    local shift = max(-0.1, min(0.1, dx * 0.5))
    if wheel.x * dx > 0 then shift = 0 end
    if hit > 0.05 and not wheel.bent and not wheel.gone then
      wheel.bent = true
      local tilt = min(0.09, hit * 0.2)
      for _, mesh in ipairs(wheel.meshes) do
        mesh.rest = ref_copy(mesh)
        local raw, m = mesh.verts.raw, mesh.m
        for i = 0, mesh.count - 1 do
          local v, n = raw[i].pos, raw[i].normal
          local z = v.x * m[2] + v.y * m[5] + v.z * m[8] + m[11]
          local move = shift + tilt * z
          v.x, v.y, v.z = v.x + move * m[0], v.y + move * m[3], v.z + move * m[6]
          local lean = tilt * (n.x * m[0] + n.y * m[3] + n.z * m[6])
          n.x, n.y, n.z = n.x - lean * m[2], n.y - lean * m[5], n.z - lean * m[8]
        end
        mesh.dirty = true
        mesh.ref:alterVertices(mesh.verts)
      end
    end
  end
end

----------------------------------------------------------------------------------------------------
-- Parts that come off. A car model rarely has a separate bumper, but its panel gaps are there: the metal
-- folds sharply at each of them. Following those folds gives back the real panels, so a bumper leaves
-- along its own joints, in one piece. It first hangs by one side, then becomes a loose object.

local loose = {}
local LOOSE_MAX = 28
local prepare, apart, outline, feel, layout, hitTrack, ready, habits, tear

local function setMatrix(o)
  local m, R, p = o.matrix, o.R, o.p
  local a, b, c, d = m.row1, m.row2, m.row3, m.row4
  a.x, a.y, a.z, a.w = R[1], R[2], R[3], 0
  b.x, b.y, b.z, b.w = R[4], R[5], R[6], 0
  c.x, c.y, c.z, c.w = R[7], R[8], R[9], 0
  d.x, d.y, d.z, d.w = p[1], p[2], p[3], 1
end

-- One step of a rigid body: gravity, contacts of its corners with the road, walls
local function fly(o, dt)
  local p, v, w, R = o.p, o.v, o.w, o.R
  o.age = o.age + dt
  v[2] = v[2] - 9.81 * dt
  local air = 1 - 0.12 * dt
  v[1], v[2], v[3] = v[1] * air, v[2] * air, v[3] * air
  p[1], p[2], p[3] = p[1] + v[1] * dt, p[2] + v[2] * dt, p[3] + v[3] * dt

  -- turn the axes, then make them square again
  for i = 1, 7, 3 do
    local x, y, z = R[i], R[i + 1], R[i + 2]
    R[i], R[i + 1], R[i + 2] = x + (w[2] * z - w[3] * y) * dt, y + (w[3] * x - w[1] * z) * dt, z + (w[1] * y - w[2] * x) * dt
  end
  local l = 1 / sqrt(R[1] * R[1] + R[2] * R[2] + R[3] * R[3])
  R[1], R[2], R[3] = R[1] * l, R[2] * l, R[3] * l
  local k = R[1] * R[4] + R[2] * R[5] + R[3] * R[6]
  R[4], R[5], R[6] = R[4] - k * R[1], R[5] - k * R[2], R[6] - k * R[3]
  l = 1 / sqrt(R[4] * R[4] + R[5] * R[5] + R[6] * R[6])
  R[4], R[5], R[6] = R[4] * l, R[5] * l, R[6] * l
  R[7], R[8], R[9] = R[2] * R[6] - R[3] * R[5], R[3] * R[4] - R[1] * R[6], R[1] * R[5] - R[2] * R[4]

  if not o.ground or o.age - o.looked > 0.05 then
    o.looked = o.age
    local down = physics.raycastTrack(vec3(p[1], p[2] + 0.8, p[3]), vec3(0, -1, 0), 8)
    if down >= 0 then o.ground = p[2] + 0.8 - down elseif not o.ground or o.age > 6 then o.ground = -1e6 end
    local flat = sqrt(v[1] * v[1] + v[3] * v[3])
    if flat > 1 then
      local hit, normal = vec3(), vec3()
      local far = physics.raycastTrack(vec3(p[1], p[2] + 0.1, p[3]), vec3(v[1] / flat, 0, v[3] / flat), o.radius + flat * 0.06, hit, normal)
      if far >= 0 and abs(normal.y) < 0.7 then
        local into = v[1] * normal.x + v[3] * normal.z
        if into < 0 then
          v[1], v[3] = v[1] - 1.35 * into * normal.x, v[3] - 1.35 * into * normal.z
          w[2] = w[2] + (math.random() - 0.5) * 6
        end
      end
    end
  end

  local touching, g = false, o.ground
  for i = 1, #o.points, 3 do
    local a, b, c = o.points[i], o.points[i + 1], o.points[i + 2]
    local x, y, z = a * R[1] + b * R[4] + c * R[7], a * R[2] + b * R[5] + c * R[8], a * R[3] + b * R[6] + c * R[9]
    local deep = g - (p[2] + y)
    if deep > 0 then
      touching = true
      p[2] = p[2] + deep * 0.5
      local vx, vy, vz = v[1] + w[2] * z - w[3] * y, v[2] + w[3] * x - w[1] * z, v[3] + w[1] * y - w[2] * x
      if vy < 0 then
        local push = -(vy < -1 and 1.3 or 1) * vy / (1 + (x * x + z * z) / o.inertia)
        v[2] = v[2] + push
        w[1], w[3] = w[1] - z * push / o.inertia, w[3] + x * push / o.inertia
        -- friction, never more than what stops the point
        local s = sqrt(vx * vx + vz * vz)
        if s > 1e-3 then
          local grip = min(o.grip * push, s / (1 + (y * y) / o.inertia) * 0.8) / s
          local fx, fz = -vx * grip, -vz * grip
          v[1], v[3] = v[1] + fx, v[3] + fz
          w[1], w[2], w[3] = w[1] + y * fz / o.inertia, w[2] + (z * fx - x * fz) / o.inertia, w[3] - y * fx / o.inertia
        end
      end
    end
  end
  local spin = sqrt(w[1] * w[1] + w[2] * w[2] + w[3] * w[3])
  local slow = (touching and 1 - 1.6 * dt or 1 - 0.15 * dt) * (spin > 40 and 40 / spin or 1)
  w[1], w[2], w[3] = w[1] * slow, w[2] * slow, w[3] * slow
  if touching and v[1] * v[1] + v[2] * v[2] + v[3] * v[3] < 0.12 and spin < 0.9 then
    o.still = o.still + dt
    if o.still > 0.5 then o.asleep = true end
  else
    o.still = 0
  end
  if o.age > 60 or p[2] < g - 60 and g > -1e5 or g < -1e5 and o.age > 8 then o.asleep = true end
end

local function flyAll(dt)
  for i = 1, #loose do
    local o = loose[i]
    if not o.asleep then
      fly(o, dt * 0.5)
      if not o.asleep then fly(o, dt * 0.5) end
      setMatrix(o)
    end
  end
end

-- A ready-made loose object starts to fly
local function launch(name, node, matrix, half, R, p, v, w, wheel)
  local radius = sqrt(half[1] ^ 2 + half[2] ^ 2 + half[3] ^ 2)
  local o = { name = name, node = node, matrix = matrix, R = R, p = p, v = v, w = w,
    age = 0, looked = 0, still = 0, radius = radius, inertia = max(0.012, radius * radius * 0.28), grip = 0.65, points = {} }
  local q = o.points
  if wheel then
    for i = 0, 15 do
      local a = i * 0.3927
      for s = -1, 1, 2 do
        q[#q + 1], q[#q + 2], q[#q + 3] = s * half[1], half[2] * math.cos(a), half[3] * sin(a)
      end
    end
  else
    for i = 0, 7 do
      q[#q + 1] = (i % 2 == 0 and -1 or 1) * half[1]
      q[#q + 1] = (floor(i / 2) % 2 == 0 and -1 or 1) * half[2]
      q[#q + 1] = (i < 4 and -1 or 1) * half[3]
    end
  end
  setMatrix(o)
  loose[#loose + 1] = o
  node:setVisible(true)
  node:clearMotion()
  return o
end

local function dropLoose()
  for i = 1, #loose do loose[i].node:setVisible(false) end
  loose = {}
end

-- World placement of a point of the car, with the car's axes
local function placed(c, x, y, z)
  local b = plain(c.body:getWorldTransformationRaw())
  return { b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8] },
    { x * b[0] + y * b[3] + z * b[6] + b[9], x * b[1] + y * b[4] + z * b[7] + b[10], x * b[2] + y * b[5] + z * b[8] + b[11] }
end

-- shock: the speed the car is left with, and the way the wall pushes. Without it, the part just falls off
local function thrown(index, R, x, z, force, shock)
  local u = shock or ac.getCar(index).velocity
  local ux, uy, uz = shock and u.vx or u.x, shock and u.vy or u.y, shock and u.vz or u.z
  local out, up = force * 0.11 + 0.6, 0.8 + force * 0.10
  local l = max(0.3, sqrt(x * x + z * z))
  local lx, lz = x / l * out, z / l * out
  local back = shock and force * (0.05 + 0.13 * math.random()) or 0
  return { ux * 0.9 + lx * R[1] + lz * R[7] + back * (shock and shock.nx or 0), max(0, uy) + up, uz * 0.9 + lx * R[3] + lz * R[9] + back * (shock and shock.nz or 0) },
    { (math.random() - 0.5) * force * 0.8, (math.random() - 0.5) * force * 0.6, (math.random() - 0.5) * force * 0.8 }
end

-- What the car can lose. inside(): in car space, on the undamaged shape. at: where the dent is measured
function listParts(c)
  c.parts = {}
  if #c.wheels < 4 then return end
  local W, F, B, H, zf, zr, R = 0, -9, 9, 0, -9, 9, 0
  for _, wheel in ipairs(c.wheels) do
    W, zf, zr, R = max(W, abs(wheel.x)), max(zf, wheel.z), min(zr, wheel.z), max(R, wheel.y)
  end
  if R < 0.2 or R > 0.6 or zf - zr < 1.5 then R = 0.34 end
  W = W + 0.17
  for _, mesh in ipairs(c.meshes) do
    if mesh.solid and mesh.lod == 1 then
      local b = mesh.box
      F, B = max(F, b[6]), min(B, b[3])
      if b[3] < 0.3 and b[6] > -0.3 then H = max(H, b[5]) end
    end
  end
  F, B, H = min(F, zf + 1.3), max(B, zr - 1.4), min(H, 1.45)
  c.size = { W = W, F = F, B = B, H = H, zf = zf, zr = zr, R = R }
  local function add(part)
    part.stress, part.share, part.take = 0, part.share or 0.55, {}
    c.parts[#c.parts + 1] = part
  end
  local nose, tail = zf + 0.72 * R, zr - 0.72 * R
  local hingeY = 0.36 * H
  -- share: how much of a panel must lie in the zone for the panel to belong to the part
  add({ name = 'pare-chocs avant', slot = 1, need = 0.13, box = { -9, -1, nose, 9, 0.5 * H, 9 },
    low = function(_, y, z) return z > nose + 0.02 and y < 0.17 end,
    inside = function(x, y, z)
      local lamp = abs(x) > 0.42 * W and y > 0.45 * H and z < F - 0.22
      return z > nose and y < 0.5 * H and not lamp and (abs(x) > 0.5 * W or z > F - 0.42)
    end,
    at = { 0, 0.4, F - 0.12, 0.6 * W, 0.4, F - 0.25, -0.6 * W, 0.4, F - 0.25 },
    hinge = { 0.9 * W, hingeY, nose + 0.1, 0.12, 0.95, 0.3, 0.16 }, mirrored = true, shake = 1 })
  add({ name = 'pare-chocs arrière', slot = 2, need = 0.13, box = { -9, -1, -9, 9, 0.64 * H, tail },
    low = function(_, y, z) return z < tail - 0.02 and y < 0.17 end,
    inside = function(x, y, z) return z < tail and y < 0.64 * H and (abs(x) > 0.5 * W or z < B + 0.42) end,
    at = { 0, 0.4, B + 0.12, 0.6 * W, 0.4, B + 0.25, -0.6 * W, 0.4, B + 0.25 },
    hinge = { 0.9 * W, hingeY, tail - 0.1, -0.12, -0.95, 0.3, 0.16 }, mirrored = true, shake = 1 })
  add({ name = 'capot', slot = 10, need = 0.24, share = 0.8, box = { -0.8 * W, 0.41 * H, zf - 0.56, 0.8 * W, 9, 9 },
    inside = function(x, y, z) return z > zf - 0.56 and y > 0.41 * H and abs(x) < (z > zf + 0.26 and 0.56 or 0.76) * W end,
    at = { 0, 0.6 * H, zf + R, 0, 0.6 * H, F - 0.2 },
    hinge = { 0, 0.68 * H, zf - 0.52, -1, 0, 0, 1.0 }, wind = true })
  add({ name = 'aileron', slot = 3, need = 0.2, box = { -9, 0.79 * H, -9, 9, 9, zr - 0.3 },
    inside = function(_, y, z) return z < zr - 0.3 and y > 0.79 * H end, at = { 0, 0.9, B + 0.2 },
    hinge = { 0, 0.72 * H, zr - 0.5, 0.2, 0, 0.98, 0.16 }, mirrored = true, shake = 0.5 })
  add({ name = 'capot moteur', slot = 13, need = 0.26, share = 0.75, box = { -9, 0.58 * H, -9, 9, 9, zr - 0.25 },
    inside = function(x, y, z) return z < zr - 0.25 and (y > 0.79 * H or y > 0.6 * H and abs(x) < 0.79 * W) end, at = { 0, 0.62 * H, B + 0.2 },
    hinge = { 0, 0.8 * H, zr - 0.3, 1, 0, 0, 0.3 }, shake = 1 })
  for s = 1, -1, -2 do
    local side, k = s > 0 and 'gauche' or 'droit', s > 0 and 0 or 1
    add({ name = 'rétroviseur ' .. side, slot = 4 + k, need = 0.035,
      box = { s > 0 and W - 0.14 or -9, 0.58 * H, zr + 0.8, s > 0 and 9 or 0.14 - W, 9, zf },
      inside = function(x, y, z) return x * s > W - 0.14 and y > 0.58 * H and z > zr + 0.8 and z < zf - 0.3 end,
      at = { s * W, 0.68 * H, 0.3 }, hinge = { s * (W - 0.1), 0.66 * H, 0.36, 0, s, 0.2, 1.1 }, shake = 0.3 })
    local front, rear = zf - R - 0.12, zr + R + 0.28
    add({ name = 'portière ' .. side, slot = 6 + k, need = 0.14, share = 0.7,
      box = { s > 0 and 0.72 * W or -9, 0.16 * H, rear - 0.1, s > 0 and 9 or -0.72 * W, 0.74 * H, front + 0.1 },
      inside = function(x, y, z) return x * s > 0.72 * W and y > 0.16 * H and y < 0.74 * H and z > rear - 0.1 and z < front + 0.1 end,
      at = { s * 0.92 * W, 0.5, (front + rear) / 2, s * 0.92 * W, 0.5, front - 0.2, s * 0.92 * W, 0.5, rear + 0.2 },
      hinge = { s * 0.88 * W, 0.45, front, -0.05, -s, 0, 1.05 }, swing = s })
    add({ name = 'aile avant ' .. side, slot = 11 + k, need = 0.2, share = 0.7,
      box = { s > 0 and 0.3 * W or -9, 0.1, zf - 0.72, s > 0 and 9 or -0.36 * W, 0.74 * H, F },
      inside = function(x, y, z)
        if x * s > 0.36 * W and y > 0.36 * H and y < 0.74 * H and z > zf - 0.72 and z < F then return true end
        return x * s > 0.3 * W and y > 0.1 and (y - R) * (y - R) + (z - zf) * (z - zf) < 2.4 * R * R     -- arch liner
      end,
      at = { s * 0.9 * W, 0.55 * H, zf, s * 0.8 * W, 0.55 * H, zf + 0.5 },
      hinge = { s * 0.8 * W, 0.6 * H, zf - 0.6, 0.1, s, 0, 0.14 }, shake = 0.8 })
    add({ name = 'bas de caisse ' .. side, slot = 8 + k, need = 0.13,
      box = { s > 0 and 0.8 * W or -9, -1, zr + R, s > 0 and 9 or -0.8 * W, 0.44 * H, zf - R }, share = 0.5,
      inside = function(x, y, z) return x * s > 0.8 * W and y < 0.26 * H and z > zr + R and z < zf - R end,
      at = { s * 0.92 * W, 0.3, 0 }, hinge = { s * 0.87 * W, 0.25, zf - R, -1, 0, 0, 0.07 }, shake = 0.6 })
  end
end

-- Panels of a mesh: triangles that touch without a sharp fold between them. This is what finds the joints.
local FOLD = 0.788                                     -- cosine of 38 degrees
local function panels(mesh)
  if mesh.panel then return end
  local raw, n = (mesh.rest or mesh.verts).raw, mesh.count
  mesh.idx = mesh.idx or (mesh.home or mesh.ref):getIndices()
  if not mesh.idx then return end
  local weld, spot = {}, {}
  for i = 0, n - 1 do
    local p = raw[i].pos
    local key = (floor(p.x * 1500 + 0.5) + 8192) * 268435456 + (floor(p.y * 1500 + 0.5) + 8192) * 16384 + floor(p.z * 1500 + 0.5) + 8192
    local first = spot[key]
    if first then weld[i] = first else spot[key] = i weld[i] = i end
    if i % 256 == 255 then breathe() end
  end
  local parent, one, two, nx, ny, nz = {}, {}, {}, {}, {}, {}
  local function top(i)
    while parent[i] ~= i do
      parent[i] = parent[parent[i]]
      i = parent[i]
    end
    return i
  end
  local idx, faces = mesh.idx.raw, floor(mesh.idx:size() / 3)
  for f = 0, faces - 1 do
    local a, b, e = idx[f * 3], idx[f * 3 + 1], idx[f * 3 + 2]
    local p, q, r = raw[a].pos, raw[b].pos, raw[e].pos
    local ux, uy, uz, vx, vy, vz = q.x - p.x, q.y - p.y, q.z - p.z, r.x - p.x, r.y - p.y, r.z - p.z
    local x, y, z = uy * vz - uz * vy, uz * vx - ux * vz, ux * vy - uy * vx
    local l = sqrt(x * x + y * y + z * z)
    parent[f] = f
    if l > 1e-10 then
      x, y, z = x / l, y / l, z / l
      nx[f], ny[f], nz[f] = x, y, z
      a, b, e = weld[a], weld[b], weld[e]
      for k = 1, 3 do
        local i, j = a, b
        if k == 2 then i, j = b, e elseif k == 3 then i, j = e, a end
        local key = i < j and i * 65536 + j or j * 65536 + i
        local g = one[key]
        if not g then one[key] = f
        else
          if x * nx[g] + y * ny[g] + z * nz[g] > FOLD then parent[top(f)] = top(g) end
          g = two[key]
          if not g then two[key] = f elseif x * nx[g] + y * ny[g] + z * nz[g] > FOLD then parent[top(f)] = top(g) end
        end
      end
    end
    if f % 96 == 95 then breathe() end
  end
  for f = 0, faces - 1 do
    parent[f] = top(f)
    if f % 1024 == 1023 then breathe() end
  end
  mesh.panel, mesh.faces = parent, faces
end

function apart(box, b)
  return b[4] < box[1] or b[1] > box[4] or b[5] < box[2] or b[2] > box[5] or b[6] < box[3] or b[3] > box[6]
end

-- Splits a mesh: triangles taken by the part, triangles left on the car. set: panels to take (close-up
-- model), or nil to cut by place (simplified models, only seen from afar)
local function split(mesh, part, set)
  mesh.idx = mesh.idx or (mesh.home or mesh.ref):getIndices()
  if not mesh.idx then return nil end
  local raw, m, idx = (mesh.rest or mesh.verts).raw, mesh.m, mesh.idx.raw
  local gone, panel, inside, low = mesh.lost or {}, mesh.panel, part.inside, part.low
  local taken, left, mine, t, l = {}, {}, {}, 0, 0
  for f = 0, floor(mesh.idx:size() / 3) - 1 do
    if not gone[f] then
      local a, b, e = idx[f * 3], idx[f * 3 + 1], idx[f * 3 + 2]
      local take
      if set then take = set[panel[f]] end
      if not set or low and not take then
        local p, q, r = raw[a].pos, raw[b].pos, raw[e].pos
        local x, y, z = (p.x + q.x + r.x) / 3, (p.y + q.y + r.y) / 3, (p.z + q.z + r.z) / 3
        if m then
          x, y, z = x * m[0] + y * m[3] + z * m[6] + m[9], x * m[1] + y * m[4] + z * m[7] + m[10], x * m[2] + y * m[5] + z * m[8] + m[11]
        end
        if set then take = low(x, y, z) else take = inside(x, y, z) or low and low(x, y, z) end
      end
      if take then taken[t + 1], taken[t + 2], taken[t + 3] = a, b, e t = t + 3 mine[#mine + 1] = f
      else left[l + 1], left[l + 2], left[l + 3] = a, b, e l = l + 3 end
    end
    if f % 512 == 511 then breathe() end
  end
  if t == 0 then return nil end
  mesh.lost = gone
  for i = 1, #mine do gone[mine[i]] = true end
  return taken, left
end

-- Decides once, while the car is still intact, which panels each part is made of
function prepare(c)
  if c.prepared then return end
  c.prepared = true
  for _, mesh in ipairs(c.meshes) do
    if mesh.lod == 1 and not mesh.keep and not mesh.off and not mesh.bone then
      local near = {}
      for _, part in ipairs(c.parts) do if not apart(part.box, mesh.box) then near[#near + 1] = part end end
      if #near > 0 then panels(mesh) end
      if #near > 0 and mesh.panel then
        local raw, m, idx, total, ins, union, owned = (mesh.rest or mesh.verts).raw, mesh.m, mesh.idx.raw, {}, {}, {}, {}
        for k = 1, #near do ins[k] = {} end
        for f = 0, mesh.faces - 1 do
          local p, q, r = raw[idx[f * 3]].pos, raw[idx[f * 3 + 1]].pos, raw[idx[f * 3 + 2]].pos
          local ux, uy, uz, vx, vy, vz = q.x - p.x, q.y - p.y, q.z - p.z, r.x - p.x, r.y - p.y, r.z - p.z
          local X, Y, Z = uy * vz - uz * vy, uz * vx - ux * vz, ux * vy - uy * vx
          local area = sqrt(X * X + Y * Y + Z * Z)
          local x, y, z = (p.x + q.x + r.x) / 3, (p.y + q.y + r.y) / 3, (p.z + q.z + r.z) / 3
          if m then
            x, y, z = x * m[0] + y * m[3] + z * m[6] + m[9], x * m[1] + y * m[4] + z * m[7] + m[10], x * m[2] + y * m[5] + z * m[8] + m[11]
          end
          local id = mesh.panel[f]
          total[id] = (total[id] or 0) + area
          local any = false
          for k = 1, #near do
            if near[k].inside(x, y, z) then ins[k][id] = (ins[k][id] or 0) + area any = true end
            if near[k].low and near[k].low(x, y, z) then near[k].take[mesh] = near[k].take[mesh] or {} any = true end
          end
          if any then union[id] = (union[id] or 0) + area end
          if f % 128 == 127 then breathe() end
        end
        for k, part in ipairs(near) do
          local set, any = part.take[mesh] or {}, part.take[mesh] ~= nil
          for id, v in pairs(ins[k]) do if v > part.share * total[id] then set[id] = true any = true owned[id] = true part.area = (part.area or 0) + v / 2 end end
          if any then part.take[mesh] = set end
          breathe()
        end
        for id, v in pairs(union) do
          if not owned[id] and total[id] < 0.12 and v > 0.6 * total[id] then
            local best, most = nil, 0
            for k, part in ipairs(near) do if (ins[k][id] or 0) > most then best, most = part, ins[k][id] end end
            if best then best.take[mesh] = best.take[mesh] or {} best.take[mesh][id] = true end
          end
        end
        breathe()
      end
    end
  end
  outline(c)
  for _, part in ipairs(c.parts) do
    part.none = (part.area or 0) < 0.02
    if part.none then say('no separate panel for: ' .. part.name) end
  end
end

local function buffer(list)
  local out = ac.IndicesBuffer(#list)
  local raw = out.raw
  for i = 1, #list do raw[i - 1] = list[i] end
  return out
end

-- A part that has let go on one side: it stays on the car, turning about the side that still holds
local function pose(h)
  local x, y, z, c, s = h.ax, h.ay, h.az, math.cos(h.a), sin(h.a)
  local t, m = 1 - c, h.R
  m[1], m[2], m[3] = t * x * x + c, t * x * y + s * z, t * x * z - s * y
  m[4], m[5], m[6] = t * x * y - s * z, t * y * y + c, t * y * z + s * x
  m[7], m[8], m[9] = t * x * z + s * y, t * y * z - s * x, t * z * z + c
  local a, b, d = h.X - h.hx, h.Y - h.hy, h.Z - h.hz
  h.p[1], h.p[2], h.p[3] = h.hx + a * m[1] + b * m[4] + d * m[7], h.hy + a * m[2] + b * m[5] + d * m[8], h.hz + a * m[3] + b * m[6] + d * m[9]
end

local function hang(c, part, from)
  local g, side = part.hinge, 1
  if part.mirrored and from > 0 then side = -1 end     -- the side that was hit lets go
  local l = sqrt(g[4] * g[4] + g[5] * g[5] + g[6] * g[6])
  local h = { node = part.node, matrix = part.matrix, X = part.X, Y = part.Y, Z = part.Z,
    hx = g[1] * side, hy = g[2], hz = g[3], ax = g[4] / l, ay = g[5] / l * side, az = g[6] / l * side,
    most = g[7], a = 0, w = 0, t = 0, wear = 0, R = {}, p = {} }
  pose(h)
  setMatrix(h)
  part.hang = h
end

-- The part leaves the car, now: its panels on the car disappear, the ones that were waiting take off from the same place
local function leave(index, c, part, force, shock)
  if part.gone then return end
  local h = part.hang
  part.gone, part.hang = true, nil
  part.node:setVisible(false)
  local b, R = plain(c.body:getWorldTransformationRaw()), { 1, 0, 0, 0, 1, 0, 0, 0, 1 }
  local x, y, z = part.X, part.Y, part.Z
  if h then
    for i = 1, 9 do R[i] = h.R[i] end
    x, y, z = h.p[1], h.p[2], h.p[3]
  end
  local W = {}
  for i = 0, 2 do
    local u, v, w = R[i * 3 + 1], R[i * 3 + 2], R[i * 3 + 3]
    W[i * 3 + 1], W[i * 3 + 2], W[i * 3 + 3] = u * b[0] + v * b[3] + w * b[6], u * b[1] + v * b[4] + w * b[7], u * b[2] + v * b[5] + w * b[8]
  end
  local p = { x * b[0] + y * b[3] + z * b[6] + b[9], x * b[1] + y * b[4] + z * b[7] + b[10], x * b[2] + y * b[5] + z * b[8] + b[11] }
  local air = 0
  for _, sheet in ipairs(part.sheets) do
    sheet.off = true
    if sheet.air then
      air = air + 1
      if sheet.dirty then sheet.air:alterVertices(sheet.verts) end
    end
  end
  local v, w = thrown(index, { b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8] }, x, z, force, shock)
  if part.wind then v[2] = v[2] + 2.5 end
  if air > 0 then launch(part.name, part.fly, part.flyMatrix, part.half, W, p, v, w) end
  c.far = c.far or {}
  c.far[#c.far + 1] = part
  say(string.format('car %d: %s %s (%d panels)', index, part.name, h and 'fell off' or 'lost', #part.sheets))
end

-- Every frame: road, wind and cornering move what hangs, and wear out what still holds it
local function swingAll(dt)
  for index, c in pairs(cars) do
    if c.parts then
      local car
      for _, part in ipairs(c.parts) do
        local h = part.hang
        if h then
          car = car or ac.getCar(index)
          local v = car.speedKmh / 3.6
          h.t = h.t + dt
          local target
          if part.wind then
            target = 0.05 + h.most * max(0, min(1, (v - 14) / 16)) + 0.03 * sin(h.t * 17) * min(1, v / 20)
          elseif part.swing then
            local g = car.acceleration.x * part.swing
            target = max(0.04, min(h.most, 0.3 - 0.55 * g)) * max(0.15, 1 - v / 55) + 0.02 * sin(h.t * 13) * min(1, v / 15)
          else
            target = h.most * (0.7 + 0.3 * (part.shake or 1) * sin(h.t * 19) * sin(h.t * 7.3) * min(1, v / 18))
          end
          h.w = h.w + ((target - h.a) * 70 - h.w * 7) * dt
          h.a = max(0, min(h.most * 1.15, h.a + h.w * dt))
          pose(h)
          setMatrix(h)
          h.wear = h.wear + dt * (v / 22) ^ 2
          if h.wear > (part.swing and 5 or part.wind and 1.6 or 2.6) then
            leave(index, c, part, 3)
            if index == 0 then feel(c) end
          end
        end
      end
    end
  end
end

----------------------------------------------------------------------------------------------------
-- What the car is like before any damage: needed to fit what goes behind its panels.

-- Reads the undamaged outline once: how far the nose and the tail go, and the height over the struts
function outline(c)
  local S = c.size
  if not S or c.outline then return end
  local o = { nose = {}, tail = {}, topF = 0, topR = 0 }
  for b = 0, 12 do o.nose[b], o.tail[b] = -9, 9 end
  local w0 = S.W - 0.17
  for _, mesh in ipairs(c.meshes) do
    if mesh.solid and mesh.lod == 1 and not mesh.bone then
      local raw, m = (mesh.rest or mesh.verts).raw, mesh.m
      for i = 0, mesh.count - 1, 2 do
        local p = raw[i].pos
        local x, y, z = p.x, p.y, p.z
        if m then
          x, y, z = p.x * m[0] + p.y * m[3] + p.z * m[6] + m[9], p.x * m[1] + p.y * m[4] + p.z * m[7] + m[10],
            p.x * m[2] + p.y * m[5] + p.z * m[8] + m[11]
        end
        x = abs(x)
        if y > 0.3 and y < 0.56 and x < 1.25 then
          local b = floor(x * 10 + 0.5)
          if z > o.nose[b] then o.nose[b] = z end
          if z < o.tail[b] then o.tail[b] = z end
        end
        if x > 0.55 * w0 and x < 0.8 * w0 then
          if abs(z - S.zf) < 0.12 then o.topF = max(o.topF, y) elseif abs(z - S.zr) < 0.12 then o.topR = max(o.topR, y) end
        end
        if i % 1024 == 0 then breathe() end
      end
    end
  end
  c.outline = o
end



-- Which way round triangles are listed in this game's models, read from one of them, and a plain spot of its texture
function habits(ref)
  local v, i = ref:getVertices(), ref:getIndices()
  if not v or not i then return 1, 0.5, 0.5 end
  local raw, idx, sum, at = v.raw, i.raw, 0, 0
  for f = 0, min(60, floor(i:size() / 3)) - 1 do
    local a, b, e = raw[idx[f * 3]], raw[idx[f * 3 + 1]], raw[idx[f * 3 + 2]]
    local ux, uy, uz, vx, vy, vz = b.pos.x - a.pos.x, b.pos.y - a.pos.y, b.pos.z - a.pos.z, e.pos.x - a.pos.x, e.pos.y - a.pos.y, e.pos.z - a.pos.z
    local d = (uy * vz - uz * vy) * a.normal.x + (uz * vx - ux * vz) * a.normal.y + (ux * vy - uy * vx) * a.normal.z
    sum = sum + (d > 0 and 1 or d < 0 and -1 or 0)
    at = idx[f * 3]
  end
  return sum >= 0 and 1 or -1, raw[at].uv.x, raw[at].uv.y
end

----------------------------------------------------------------------------------------------------
-- Everything a shock needs is made while the car is still whole: panels cut along their joints, a second
-- set of them ready to fly, wheels ready to roll away, and what sits behind. On impact it only has to be shown.

-- Some triangles of a mesh as a mesh of their own. m2: where to put them (nil: same space as the mesh)
local function extract(mesh, list, X, Y, Z, body)
  local raw, m, map, order, n = mesh.verts.raw, mesh.m, {}, {}, #list
  local idx = ac.IndicesBuffer(n)
  local out = idx.raw
  for i = 1, n do
    local v = list[i]
    local at = map[v]
    if not at then order[#order + 1] = v at = #order - 1 map[v] = at end
    out[i - 1] = at
    if i % 2048 == 0 then breathe() end
  end
  local v = ac.VertexBuffer(#order)
  local to, box = v.raw, { 1e9, 1e9, 1e9, -1e9, -1e9, -1e9 }
  for i = 1, #order do
    local q, o = raw[order[i]], to[i - 1]
    o = to[i - 1]
    to[i - 1] = q                                    -- copies everything the game keeps in a vertex
    local p, k = q.pos, q.normal
    local x, y, z = p.x, p.y, p.z
    if m then
      x, y, z = p.x * m[0] + p.y * m[3] + p.z * m[6] + m[9], p.x * m[1] + p.y * m[4] + p.z * m[7] + m[10],
        p.x * m[2] + p.y * m[5] + p.z * m[8] + m[11]
    end
    box[1], box[2], box[3] = min(box[1], x), min(box[2], y), min(box[3], z)
    box[4], box[5], box[6] = max(box[4], x), max(box[5], y), max(box[6], z)
    if body then
      local nx, ny, nz = k.x, k.y, k.z
      if m then nx, ny, nz = k.x * m[0] + k.y * m[3] + k.z * m[6], k.x * m[1] + k.y * m[4] + k.z * m[7], k.x * m[2] + k.y * m[5] + k.z * m[8] end
      o.pos.x, o.pos.y, o.pos.z = x - X, y - Y, z - Z
      o.normal.x, o.normal.y, o.normal.z = nx, ny, nz
    end
    if i % 512 == 0 then breathe() end
  end
  return v, idx, box, #order
end

-- The same vertices once more, asked from the engine
local function second(ref, count)
  local copy = ref:getVertices()
  if not copy or copy:size() ~= count then error('no second copy of ' .. tostring(ref:name())) end
  return copy
end

local function build(node, name, from, v, idx)
  local home = from.home or from.ref
  local made = node:createMesh(name, home:materialName(), v, idx, false, false)
  if not made or #made == 0 then error('could not build ' .. name) end
  made:setMaterialsFrom(home)
  if home:isTransparent() then made:setTransparent(true) end
  return made
end

-- Points used to find how deep the metal is: a few of each mesh, in car space, before and now
local function probe(mesh)
  local raw, m, n, x, y, z = mesh.verts.raw, mesh.m, 0, mesh.px or {}, mesh.py or {}, mesh.pz or {}
  for i = 0, mesh.count - 1, 9 do
    local p = raw[i].pos
    n = n + 1
    if m then
      x[n], y[n], z[n] = p.x * m[0] + p.y * m[3] + p.z * m[6] + m[9], p.x * m[1] + p.y * m[4] + p.z * m[7] + m[10],
        p.x * m[2] + p.y * m[5] + p.z * m[8] + m[11]
    else x[n], y[n], z[n] = p.x, p.y, p.z end
  end
  if not mesh.px then
    mesh.px, mesh.py, mesh.pz = x, y, z
    local a, b, c = {}, {}, {}
    for i = 1, n do a[i], b[i], c[i] = x[i], y[i], z[i] end
    mesh.qx, mesh.qy, mesh.qz = a, b, c
  end
  mesh.pn = n
end

local LOOSE_NAME, HANG_NAME = 'KAZE_LOOSE', 'KAZE_HANG'
local function hide(node) node:setVisible(false) end
local function show(node) node:setVisible(true) end

-- Coroutines can't ask the game everything (strings and structures come back wrong): this asks from the main loop
local function outside(fn) return coroutine.yield(fn) end

-- Is this a filler: plain black, lighting off? Then it is what shows as a black hole once panels are gone
local function isBlack(ref)
  return outside(function()
    local a, d = ref:getMaterialPropertyValue(1, 'ksAmbient'), ref:getMaterialPropertyValue(1, 'ksDiffuse')
    return type(a) == 'number' and type(d) == 'number' and a + d < 0.06
  end) == true
end

-- The back of a panel that has come off shows too: its plain black gets just enough light to read as plastic
local function lighten(ref)
  outside(function()
    ref:ensureUniqueMaterials()
    ref:setMaterialProperty('ksAmbient', 0.075)
    ref:setMaterialProperty('ksDiffuse', 0.085)
  end)
end

-- The game's tyre shader squashes and shifts whatever it draws as if it still were on the car: a loose tyre
-- gets a plain one
local function rubber(ref)
  return outside(function()
    local ok, shader = pcall(function() return ref:shaderName() end)
    local name = ((ref:name() or '') .. ' ' .. (ref:materialName() or '') .. ' ' .. (ok and shader or '')):lower()
    return (name:find('tyre') or name:find('tire') or name:find('pneu')) ~= nil
  end) == true
end

local function looseTyre(from, made)
  if not rubber(from) then return end
  outside(function()
    made:ensureUniqueMaterials()
    made:applyShaderReplacements('[SHADER_REPLACEMENT_...]\nACTIVE=1\nMESHES=?\nSHADER=ksPerPixel\n')
  end)
end

-- Some models have pieces of tyre in the body itself: they have to go with their wheel
local function tyreish(mesh)
  local name = (mesh.name .. ' ' .. (mesh.ref:materialName() or '')):lower()
  return name:find('tyre') ~= nil or name:find('tire') ~= nil and not name:find('entire')
end

-- Which part takes each triangle of a mesh. A panel belongs to one part only: the first that claims it.
local function owners(c, mesh)
  local parts, own, some = {}, {}, false
  if tyreish(mesh) then
    local raw, m, idx = mesh.verts.raw, mesh.m, mesh.idx.raw
    for f = 0, mesh.faces - 1 do
      local p, q, r = raw[idx[f * 3]].pos, raw[idx[f * 3 + 1]].pos, raw[idx[f * 3 + 2]].pos
      local x, y, z = (p.x + q.x + r.x) / 3, (p.y + q.y + r.y) / 3, (p.z + q.z + r.z) / 3
      if m then
        x, y, z = x * m[0] + y * m[3] + z * m[6] + m[9], x * m[1] + y * m[4] + z * m[7] + m[10], x * m[2] + y * m[5] + z * m[8] + m[11]
      end
      for _, wheel in ipairs(c.wheels) do
        if abs(x - wheel.x) < 0.4 and (y - wheel.y) ^ 2 + (z - wheel.z) ^ 2 < 0.2 then own[f] = wheel.skin some = true break end
      end
      if f % 256 == 255 then breathe() end
    end
    return some and own or nil
  end
  for _, part in ipairs(c.parts) do if part.take[mesh] and not part.none then parts[#parts + 1] = part end end
  if #parts == 0 then return nil end
  local raw, m, idx, panel = (mesh.rest or mesh.verts).raw, mesh.m, mesh.idx.raw, mesh.panel
  for f = 0, mesh.faces - 1 do
    local id = panel[f]
    for k = 1, #parts do
      local part = parts[k]
      local mine = part.take[mesh][id]
      if not mine and part.low then
        local p, q, r = raw[idx[f * 3]].pos, raw[idx[f * 3 + 1]].pos, raw[idx[f * 3 + 2]].pos
        local x, y, z = (p.x + q.x + r.x) / 3, (p.y + q.y + r.y) / 3, (p.z + q.z + r.z) / 3
        if m then
          x, y, z = x * m[0] + y * m[3] + z * m[6] + m[9], x * m[1] + y * m[4] + z * m[7] + m[10], x * m[2] + y * m[5] + z * m[8] + m[11]
        end
        mine = part.low(x, y, z)
      end
      if mine then own[f] = part some = true break end
    end
    if f % 256 == 255 then breathe() end
  end
  return some and own or nil
end

local function presplit(c)
  if c.split or not c.parts then return end
  c.split = {}
  local made, groups = {}, {}
  for _, part in ipairs(c.parts) do groups[#groups + 1] = part end
  for _, wheel in ipairs(c.wheels) do
    wheel.skin = { name = 'pneu ' .. wheel.id }
    groups[#groups + 1] = wheel.skin
  end
  for _, mesh in ipairs(c.meshes) do
    if mesh.lod == 1 and not mesh.keep and not mesh.bone and not mesh.panel and tyreish(mesh) then
      mesh.idx = mesh.idx or mesh.ref:getIndices()
      if mesh.idx then mesh.panel, mesh.faces = {}, floor(mesh.idx:size() / 3) end
    end
    if mesh.lod == 1 and mesh.panel and not mesh.keep and not mesh.bone then
      local own = owners(c, mesh)
      if own then
        local rest, mine, idx = {}, {}, mesh.idx.raw
        for f = 0, mesh.faces - 1 do
          local part = own[f]
          local list = rest
          if part then
            list = mine[part]
            if not list then list = {} mine[part] = list end
          end
          local n = #list
          list[n + 1], list[n + 2], list[n + 3] = idx[f * 3], idx[f * 3 + 1], idx[f * 3 + 2]
          if f % 1024 == 1023 then breathe() end
        end
        made[#made + 1] = { mesh = mesh, rest = rest, mine = mine }
      end
      breathe()
    end
  end
  -- the middle of each part, all its panels together
  for _, part in ipairs(groups) do part.lo, part.hi, part.sheets = { 9, 9, 9 }, { -9, -9, -9 }, {} end
  for _, cut in ipairs(made) do
    local raw, m = cut.mesh.verts.raw, cut.mesh.m
    for part, list in pairs(cut.mine) do
      local lo, hi = part.lo, part.hi
      for i = 1, #list do
        local p = raw[list[i]].pos
        local x, y, z = p.x, p.y, p.z
        if m then
          x, y, z = p.x * m[0] + p.y * m[3] + p.z * m[6] + m[9], p.x * m[1] + p.y * m[4] + p.z * m[7] + m[10],
            p.x * m[2] + p.y * m[5] + p.z * m[8] + m[11]
        end
        lo[1], lo[2], lo[3] = min(lo[1], x), min(lo[2], y), min(lo[3], z)
        hi[1], hi[2], hi[3] = max(hi[1], x), max(hi[2], y), max(hi[3], z)
        if i % 1024 == 0 then breathe() end
      end
    end
  end
  for _, part in ipairs(groups) do
    if part.lo[1] < 8 then
      local lo, hi = part.lo, part.hi
      part.X, part.Y, part.Z = (lo[1] + hi[1]) / 2, (lo[2] + hi[2]) / 2, (lo[3] + hi[3]) / 2
      part.half = { max(0.02, (hi[1] - lo[1]) / 2), max(0.02, (hi[2] - lo[2]) / 2), max(0.02, (hi[3] - lo[3]) / 2) }
      part.node = c.body:createNode(HANG_NAME, false)
      if not part.node or #part.node == 0 then error('no node for ' .. part.name) end
      part.matrix = part.node:getTransformationRaw()
      setMatrix({ matrix = part.matrix, R = { 1, 0, 0, 0, 1, 0, 0, 0, 1 }, p = { part.X, part.Y, part.Z } })
      part.m = { [0] = 1, 0, 0, 0, 1, 0, 0, 0, 1, part.X, part.Y, part.Z }
      part.fly = ac.findNodes('carsRoot:yes'):createBoundingSphereNode(LOOSE_NAME, sqrt(part.half[1] ^ 2 + part.half[2] ^ 2 + part.half[3] ^ 2) + 0.15)
      if not part.fly or #part.fly == 0 then error('no flying node for ' .. part.name) end
      part.flyMatrix = part.fly:getTransformationRaw()
      hide(part.node) hide(part.fly)
    end
  end
  coroutine.yield()
  for _, cut in ipairs(made) do
    local mesh = cut.mesh
    mesh.fine = true
    if #cut.rest > 0 then
      local v, idx, box, count = extract(mesh, cut.rest)
      local ref = build(mesh.ref:getParent(), 'KAZE_' .. mesh.name, mesh, v, idx)
      ref:setVisible(false)
      local new = { box = box, name = mesh.name, lod = 1, ref = ref, verts = v, rest = second(ref, count), count = count, m = mesh.m,
        solid = mesh.solid, made = true, off = true, src = mesh }
      c.split[#c.split + 1] = new
      probe(new)
      breathe()
    end
    for part, list in pairs(cut.mine) do
      local v, idx, box, count = extract(mesh, list, part.X, part.Y, part.Z, true)
      local ref = build(part.node, 'KAZE_PIECE', mesh, v, idx)
      local new = { box = box, name = mesh.name, lod = 1, ref = ref, verts = v, rest = second(ref, count), count = count, m = part.m,
        solid = mesh.solid, made = true, off = true, part = part, src = mesh }
      if mesh.solid and #list >= 12 then new.air = build(part.fly, 'KAZE_PIECE', mesh, v, idx) end
      if mesh.dull == nil then mesh.dull = mesh.solid and isBlack(mesh.home or mesh.ref) end
      if mesh.dull then lighten(ref) if new.air then lighten(new.air) end end
      c.split[#c.split + 1] = new
      part.sheets[#part.sheets + 1] = new
      probe(new)
      breathe()
    end
  end
  for _, new in ipairs(c.split) do c.meshes[#c.meshes + 1] = new end
  for _, mesh in ipairs(c.meshes) do if mesh.solid and mesh.lod == 1 and not mesh.px and not mesh.fine then probe(mesh) breathe() end end
  for _, part in ipairs(groups) do if part.fly then part.fly:clearMotion() end end
  say(string.format('car: %d panels ready to come off, cut out of %d meshes', #c.split, #made))
end

-- First hit: the car made of separate panels takes the place of the model's own meshes
local function open(c)
  if c.opened or not c.split then return end
  c.opened = true
  for _, mesh in ipairs(c.meshes) do if mesh.fine then mesh.off = true mesh.ref:setVisible(false) end end
  for _, new in ipairs(c.split) do
    new.off = nil
    if not new.part then new.ref:setVisible(true) end
  end
  for _, part in ipairs(c.parts) do if part.node then show(part.node) end end
  for _, wheel in ipairs(c.wheels) do if wheel.skin and wheel.skin.node then show(wheel.skin.node) end end
end

-- The wheel as an object of its own, and what makes the car's one disappear in every level of detail
local function prewheel(c, wheel)
  local node = c.root:findNodes('WHEEL_' .. wheel.id):at(1)
  local own, half, pieces = node:findMeshes('?'), { 0.1, 0.2, 0.2 }, {}
  local fly = ac.findNodes('carsRoot:yes'):createBoundingSphereNode(LOOSE_NAME, 0.65)
  if not fly or #fly == 0 then error('no node for a wheel') end
  hide(fly)
  for i = 1, #own do
    local ref, mesh = own:at(i), nil
    for _, k in ipairs(wheel.meshes) do if same(k.ref, ref) then mesh = k break end end
    if mesh and not hiddenByGame(ref) and not ref:isTransparent() then
      local v, m = second(ref, mesh.count), mesh.m
      for k = 0, mesh.count - 1 do
        local a = v.raw[k]
        local p, n = a.pos, a.normal
        local x, y, z = p.x * m[0] + p.y * m[3] + p.z * m[6] + m[9], p.x * m[1] + p.y * m[4] + p.z * m[7] + m[10],
          p.x * m[2] + p.y * m[5] + p.z * m[8] + m[11]
        local nx, ny, nz = n.x * m[0] + n.y * m[3] + n.z * m[6], n.x * m[1] + n.y * m[4] + n.z * m[7], n.x * m[2] + n.y * m[5] + n.z * m[8]
        p.x, p.y, p.z, n.x, n.y, n.z = x, y, z, nx, ny, nz
        half[1], half[2], half[3] = max(half[1], abs(x)), max(half[2], abs(y)), max(half[3], abs(z))
        if k % 512 == 511 then breathe() end
      end
      local from = ref:getIndices()
      if from then
        pieces[#pieces + 1] = build(fly, 'KAZE_WHEEL', { ref = ref }, v, from)
        looseTyre(ref, pieces[#pieces])
      end
    end
    breathe()
  end
  half[1] = min(half[1], 0.22)
  wheel.fly, wheel.flyMatrix, wheel.half, wheel.pieces, wheel.node = fly, fly:getTransformationRaw(), half, #pieces, node
  wheel.flat = {}
  for _, what in ipairs({ 'WHEEL_', 'DISC_', 'SUSP_' }) do
    local nodes = c.root:findNodes(what .. wheel.id)
    local list = #nodes > 0 and nodes:findMeshes('?')
    for i = 1, list and #list or 0 do
      local ref = list:at(i)
      local kept, flat = ref:getVertices(), ref:getVertices()
      if kept and flat then
        for k = 0, flat:size() - 1 do
          local q, n = flat.raw[k].pos, flat.raw[k].normal
          q.x, q.y, q.z = 0, 0, 0
          n.x, n.y, n.z = 0, 0, 0
          if k % 1024 == 1023 then breathe() end
        end
        wheel.flat[#wheel.flat + 1] = { ref = ref, kept = kept, flat = flat, tyre = what == 'WHEEL_', rubber = what == 'WHEEL_' and rubber(ref) }
      end
      breathe()
    end
  end
end

-- Shards: a handful of small pieces of paint, plastic and glass, thrown at the very instant of the shock
local shards = {}
local function makeShards(c, paint, plastic)
  if #shards > 0 then return end
  local root = ac.findNodes('carsRoot:yes')
  for i = 1, 16 do
    local ref = (i % 3 == 0 and paint or plastic) or paint
    if ref then
      local turn, u0, v0 = habits(ref)
      local s, v, idx = 0.018 + 0.05 * math.random() ^ 2, ac.VertexBuffer(10), ac.IndicesBuffer(18)
      local ring = {}
      for k = 0, 4 do
        local a, r = k * 1.2566 + math.random() * 0.7, s * (0.55 + 0.75 * math.random())
        ring[k] = { math.cos(a) * r, (math.random() - 0.5) * s * 0.35, sin(a) * r }
      end
      for side = 0, 1 do
        for k = 0, 4 do
          local q = v.raw[side * 5 + k]
          q.pos.x, q.pos.y, q.pos.z = ring[k][1], ring[k][2] + (side == 0 and 0.0012 or -0.0012), ring[k][3]
          q.normal.x, q.normal.y, q.normal.z = 0, side == 0 and 1 or -1, 0
          q.uv.x, q.uv.y = u0 + ring[k][1] * 0.05, v0 + ring[k][3] * 0.05
        end
        for k = 0, 2 do
          local at, a, b, e = side * 9 + k * 3, side * 5, side * 5 + k + 1, side * 5 + k + 2
          if (turn > 0) == (side == 0) then b, e = e, b end
          idx.raw[at], idx.raw[at + 1], idx.raw[at + 2] = a, b, e
        end
      end
      local node = root:createBoundingSphereNode(LOOSE_NAME, 0.2)
      if node and #node > 0 then
        build(node, 'KAZE_SHARD', { ref = ref }, v, idx)
        hide(node)
        shards[#shards + 1] = { node = node, matrix = node:getTransformationRaw(), R = { 1, 0, 0, 0, 1, 0, 0, 0, 1 }, p = { 0, 0, 0 }, v = { 0, 0, 0 }, w = { 0, 0, 0 }, age = 99 }
      end
    end
    breathe()
  end
end

local function throwShards(x, y, z, ground, vx, vy, vz, nx, nz, speed)
  local many = min(#shards, floor(3 + speed * 0.7))
  table.sort(shards, function(a, b) return a.age > b.age end)
  for i = 1, many do
    local o = shards[i]
    local r = function() return math.random() - 0.5 end
    local fast = 0.6 + speed * 0.22
    o.age, o.ground, o.live = 0, ground, true
    o.p[1], o.p[2], o.p[3] = x + r() * 0.7, y + r() * 0.35, z + r() * 0.7
    o.v[1], o.v[2], o.v[3] = vx * 0.75 + nx * fast * math.random() + r() * fast * 1.4, max(0, vy) + fast * (0.25 + math.random() * 0.8), vz * 0.75 + nz * fast * math.random() + r() * fast * 1.4
    o.w[1], o.w[2], o.w[3] = r() * 40, r() * 40, r() * 40
    setMatrix(o)
    show(o.node)
    o.node:clearMotion()
  end
end

local function flyShards(dt)
  for i = 1, #shards do
    local o = shards[i]
    if o.live then
      local p, v, w, R = o.p, o.v, o.w, o.R
      o.age = o.age + dt
      v[2] = v[2] - 9.81 * dt
      p[1], p[2], p[3] = p[1] + v[1] * dt, p[2] + v[2] * dt, p[3] + v[3] * dt
      if p[2] < o.ground + 0.012 then
        p[2] = o.ground + 0.012
        v[1], v[2], v[3] = v[1] * 0.62, v[2] < -0.6 and -0.34 * v[2] or 0, v[3] * 0.62
        w[1], w[2], w[3] = w[1] * 0.55, w[2] * 0.8, w[3] * 0.55
        if v[1] * v[1] + v[3] * v[3] < 0.02 and v[2] == 0 then o.live = false R[4], R[5], R[6] = 0, 1, 0 end
      end
      for k = 1, 7, 3 do
        local x, y, z = R[k], R[k + 1], R[k + 2]
        R[k], R[k + 1], R[k + 2] = x + (w[2] * z - w[3] * y) * dt, y + (w[3] * x - w[1] * z) * dt, z + (w[1] * y - w[2] * x) * dt
      end
      local l = 1 / max(1e-6, sqrt(R[1] * R[1] + R[2] * R[2] + R[3] * R[3]))
      R[1], R[2], R[3] = R[1] * l, R[2] * l, R[3] * l
      local k = R[1] * R[4] + R[2] * R[5] + R[3] * R[6]
      R[4], R[5], R[6] = R[4] - k * R[1], R[5] - k * R[2], R[6] - k * R[3]
      l = 1 / max(1e-6, sqrt(R[4] * R[4] + R[5] * R[5] + R[6] * R[6]))
      R[4], R[5], R[6] = R[4] * l, R[5] * l, R[6] * l
      R[7], R[8], R[9] = R[2] * R[6] - R[3] * R[5], R[3] * R[4] - R[1] * R[6], R[1] * R[5] - R[2] * R[4]
      setMatrix(o)
      if o.age > 12 then o.live = false end
    end
  end
end

----------------------------------------------------------------------------------------------------
-- What is behind the panels. Car models are hollow, or lined with plain black: crash beams, radiators, rails,
-- strut towers, engine or boot, exhaust, hoses and wiring come from KazeKit.kn5, drawn for a reference car and
-- fitted here to the size and outline of this one. They bend with the rest.

local REF = { w = 0.80, zf = 1.23, zr = -1.23, R = 0.34, F = 2.12, B = -2.20, topF = 0.70, topR = 0.74 }
local kit = {}

local function openKit()
  if kit.tried then return kit.ref end
  kit.tried = true
  kit.ref = outside(function()
    local root = ac.findNodes('carsRoot:yes'):createNode('KAZE_KIT', false)
    local ref = root:loadKN5('KazeKit.kn5')
    if not ref or #ref == 0 then return nil end
    root:setVisible(false)
    kit.root = root
    local list, by = root:findMeshes('?'), {}
    for i = 1, #list do by[list:at(i):name()] = list:at(i) end
    kit.by = by
    return ref
  end)
  if not kit.ref then say('no mechanical kit, plain structure instead') end
  return kit.ref
end

-- How far out the skin goes, on a 10 cm grid: from above, from each side, from the front and from the back.
-- Nothing of the kit may go through it.
local function hull(c)
  if c.hull then return c.hull end
  local h = { top = {}, side = {}, front = {}, back = {} }
  local function mark(t, a, b, v)
    local k = (floor(a * 10) + 60) * 256 + floor(b * 10) + 60
    if not t[k] or v > t[k] then t[k] = v end
  end
  local n = 0
  for _, mesh in ipairs(c.meshes) do
    if mesh.solid and mesh.lod == 1 and not mesh.bone and not mesh.made then
      local raw, m, idx = (mesh.rest or mesh.verts).raw, mesh.m, mesh.idx or mesh.ref:getIndices()
      local function spot(x, y, z)
        if m then
          x, y, z = x * m[0] + y * m[3] + z * m[6] + m[9], x * m[1] + y * m[4] + z * m[7] + m[10], x * m[2] + y * m[5] + z * m[8] + m[11]
        end
        mark(h.top, x, z, y)
        mark(h.side, z, y, abs(x))
        if z > 0 then mark(h.front, x, y, z) else mark(h.back, x, y, -z) end
      end
      for f = 0, idx and idx:size() - 1 or -1, 3 do
        local p, q, r = raw[idx.raw[f]].pos, raw[idx.raw[f + 1]].pos, raw[idx.raw[f + 2]].pos
        spot(p.x, p.y, p.z)
        spot((p.x + q.x) / 2, (p.y + q.y) / 2, (p.z + q.z) / 2)
        spot((q.x + r.x) / 2, (q.y + r.y) / 2, (q.z + r.z) / 2)
        spot((r.x + p.x) / 2, (r.y + p.y) / 2, (r.z + p.z) / 2)
        n = n + 1
        if n % 192 == 0 then breathe() end
      end
    end
  end
  function h.at(t, a, b)
    local i, j = floor(a * 10) + 60, floor(b * 10) + 60
    local v = t[i * 256 + j]
    if v then return v end
    for u = -1, 1 do for w = -1, 1 do
      local o = t[(i + u) * 256 + j + w]
      if o and (not v or o < v) then v = o end
    end end
    return v
  end
  c.hull = h
  return h
end

-- The paint of the car, and a spot of its texture close to a point
local function paintOf(c)
  if c.paint ~= nil then return c.paint end
  local best, most = nil, 0
  for _, mesh in ipairs(c.meshes) do
    if mesh.solid and mesh.lod == 1 and not mesh.keep and not mesh.bone and not mesh.made then
      local name = (mesh.name .. ' ' .. (mesh.ref:materialName() or '')):lower()
      local b, score = mesh.box, mesh.count
      if name:find('paint') or name:find('carros') then score = score * 30 elseif name:find('body') or name:find('ext') then score = score * 4 end
      if name:find('int') and not name:find('paint') or name:find('glass') or name:find('light') or name:find('plastic') or name:find('black') or name:find('rim') or name:find('carbon') then score = score * 0.02 end
      if b[6] - b[3] < 1 then score = score * 0.1 end
      if score > most then best, most = mesh, score end
    end
  end
  c.paint = best or false
  return c.paint
end

local function paintSpot(mesh, x, y, z)
  local raw, m, best, u, v = (mesh.rest or mesh.verts).raw, mesh.m, 1e9, 0.5, 0.5
  for i = 0, mesh.count - 1, 3 do
    local p = raw[i].pos
    local a, b, e = p.x, p.y, p.z
    if m then a, b, e = p.x * m[0] + p.y * m[3] + p.z * m[6] + m[9], p.x * m[1] + p.y * m[4] + p.z * m[7] + m[10], p.x * m[2] + p.y * m[5] + p.z * m[8] + m[11] end
    local q = (a - x) ^ 2 + (b - y) ^ 2 + (e - z) ^ 2
    if q < best then best, u, v = q, raw[i].uv.x, raw[i].uv.y end
    if i % 1536 == 0 then breathe() end
  end
  return u, v
end

local function addBone(c, id, from, v, idx, wheel, group)
  local made = c.body:createMesh('KAZE_BONE', from:materialName(), v, idx, false, false)
  if not made or #made == 0 then return end
  made:setMaterialsFrom(from)
  made:setVisible(false)
  local count = v:size()
  local box, raw = { 9, 9, 9, -9, -9, -9 }, v.raw
  for i = 0, count - 1 do
    local p = raw[i].pos
    box[1], box[2], box[3] = min(box[1], p.x), min(box[2], p.y), min(box[3], p.z)
    box[4], box[5], box[6] = max(box[4], p.x), max(box[5], p.y), max(box[6], p.z)
    if i % 1024 == 1023 then breathe() end
  end
  local new = { box = box, name = 'KAZE_BONE_' .. id, lod = 1, keep = true, bone = true, wheel = wheel, group = group, ref = made, verts = v,
    rest = second(made, count), count = count, solid = false, off = true }
  if group ~= 'shell' then probe(new) end
  c.meshes[#c.meshes + 1] = new
  breathe()
  return new
end

-- One element of the kit, moved to where it belongs on this car
local function place(c, name, move, zone, wheel, mirror, spot, group)
  for _, kind in ipairs({ 'metal', 'mat', 'caisse' }) do
    local ref = kit.by[name .. '~' .. kind]
    if ref then
      local v, idx = ref:getVertices(), ref:getIndices()
      local raw, h = v.raw, c.hull
      local from, u, w = ref, nil, nil
      if kind == 'caisse' and paintOf(c) then
        local mesh = paintOf(c)
        from = mesh.home or mesh.ref
        u, w = paintSpot(mesh, spot[1], spot[2], spot[3])
      end
      for i = 0, v:size() - 1 do
        local q = raw[i]
        local p, n = q.pos, q.normal
        local x, y, z = move(p.x, p.y, p.z)
        if mirror then x, n.x = -x, -n.x end
        if zone then                                 -- never through the skin
          local lid, wall = h.at(h.top, x, z), h.at(h.side, z, y)
          if lid and y > lid - 0.035 and lid > 0.4 then y = lid - 0.035 end
          if wall and abs(x) > wall - 0.045 and wall > 0.45 then x = x > 0 and wall - 0.045 or 0.045 - wall end
          local far = zone > 0 and h.at(h.front, x, y) or zone < 0 and h.at(h.back, x, y)
          if far and z * zone > far - 0.05 then z = (far - 0.05) * zone end
        end
        p.x, p.y, p.z = x, y, z
        if u then q.uv.x, q.uv.y = u, w end
        if i % 256 == 255 then breathe() end
      end
      if mirror then
        for i = 0, idx:size() - 1, 3 do idx.raw[i + 1], idx.raw[i + 2] = idx.raw[i + 2], idx.raw[i + 1] end
      end
      addBone(c, name, from, v, idx, wheel, group)
    end
  end
end

-- The model's own black lining: same shape, but with the look of an underbody. Its ends make room for the kit.
local function relining(c, S)
  local dark = kit.by['DESSOUS~dessous']
  if not dark then return end
  local h, list = c.hull, {}
  for _, mesh in ipairs(c.meshes) do list[#list + 1] = mesh end
  for _, mesh in ipairs(list) do
    if mesh.solid and mesh.lod == 1 and not mesh.keep and not mesh.bone and not mesh.made and mesh.count > 60 then
      local b, name = mesh.box, mesh.name:lower()
      if (b[6] - b[3] > 1.6 or b[4] - b[1] > 1.1) and not name:find('light') and not name:find('lamp') and isBlack(mesh.home or mesh.ref) then
        -- plain black trim on the outside keeps its look: only what is hidden behind the skin changes
        local raw, m, out, all = (mesh.rest or mesh.verts).raw, mesh.m, 0, 0
        for i = 0, mesh.count - 1, 5 do
          local p = raw[i].pos
          local x, y, z = p.x, p.y, p.z
          if m then x, y, z = p.x * m[0] + p.y * m[3] + p.z * m[6] + m[9], p.x * m[1] + p.y * m[4] + p.z * m[7] + m[10], p.x * m[2] + p.y * m[5] + p.z * m[8] + m[11] end
          local lid, wall = h.at(h.top, x, z), h.at(h.side, z, y)
          all = all + 1
          if y > 0.25 and (lid and y > lid - 0.02 or wall and abs(x) > wall - 0.015) then out = out + 1 end
        end
        if out < all * 0.3 then
          local v, src = ac.VertexBuffer(mesh.count), mesh.idx or mesh.ref:getIndices()
          local to = v.raw
          for i = 0, mesh.count - 1 do
            to[i] = raw[i]
            local q = to[i]
            local p, n = q.pos, q.normal
            if m then
              local x, y, z, a, b2, e = p.x, p.y, p.z, n.x, n.y, n.z
              p.x, p.y, p.z = x * m[0] + y * m[3] + z * m[6] + m[9], x * m[1] + y * m[4] + z * m[7] + m[10], x * m[2] + y * m[5] + z * m[8] + m[11]
              n.x, n.y, n.z = a * m[0] + b2 * m[3] + e * m[6], a * m[1] + b2 * m[4] + e * m[7], a * m[2] + b2 * m[5] + e * m[8]
            end
            local ax, ay, az = abs(n.x), abs(n.y), abs(n.z)
            if ay >= ax and ay >= az then q.uv.x, q.uv.y = p.z * 1.05, p.x * 1.05
            elseif ax >= az then q.uv.x, q.uv.y = p.z * 1.05, p.y * 1.05
            else q.uv.x, q.uv.y = p.x * 1.05, p.y * 1.05 end
            if i % 512 == 511 then breathe() end
          end
          local left, front, back = {}, S.zf + S.R - 0.01, S.zr - S.R + 0.01
          for f = 0, src and src:size() - 1 or -1, 3 do
            local a, e, g = src.raw[f], src.raw[f + 1], src.raw[f + 2]
            local z = (to[a].pos.z + to[e].pos.z + to[g].pos.z) / 3
            if z < front and z > back then
              local k = #left
              left[k + 1], left[k + 2], left[k + 3] = a, e, g
            end
            if f % 1536 == 1533 then breathe() end
          end
          if #left > 0 then
            addBone(c, 'dessous', dark, v, buffer(left), nil, 'lining')
            mesh.black = true
            say('black lining replaced: ' .. mesh.name)
          end
        end
      end
    end
  end
end

-- A sheet of metal has a thickness, a body panel has an edge folded inwards: made from the open edges left around
-- each part, in the paint of the car
local function folds(c)
  local paint = paintOf(c)
  if not paint or not c.split then return end
  for _, new in ipairs(c.split) do
    if new.src == paint and not new.part then
      local idx, raw, m = new.ref:getIndices(), new.verts.raw, new.m
      local weld, spot, used, n = {}, {}, {}, idx:size()
      for i = 0, new.count - 1 do
        local p = raw[i].pos
        local key = (floor(p.x * 1000 + 0.5) + 8192) * 268435456 + (floor(p.y * 1000 + 0.5) + 8192) * 16384 + floor(p.z * 1000 + 0.5) + 8192
        weld[i] = spot[key] or i
        spot[key] = weld[i]
        if i % 512 == 511 then breathe() end
      end
      for f = 0, n - 1, 3 do
        for k = 0, 2 do
          local a, b = weld[idx.raw[f + k]], weld[idx.raw[f + (k + 1) % 3]]
          local key = a < b and a * 65536 + b or b * 65536 + a
          used[key] = (used[key] or 0) + 1
        end
        if f % 768 == 765 then breathe() end
      end
      local V, count = {}, 0
      for f = 0, n - 1, 3 do
        for k = 0, 2 do
          local i, j = idx.raw[f + k], idx.raw[f + (k + 1) % 3]
          local a, b = weld[i], weld[j]
          if used[a < b and a * 65536 + b or b * 65536 + a] == 1 and count < 6000 then
            local p, q = raw[i], raw[j]
            local near = false
            local mx, my, mz = (p.pos.x + q.pos.x) / 2, (p.pos.y + q.pos.y) / 2, (p.pos.z + q.pos.z) / 2
            if m then mx, my, mz = mx * m[0] + my * m[3] + mz * m[6] + m[9], mx * m[1] + my * m[4] + mz * m[7] + m[10], mx * m[2] + my * m[5] + mz * m[8] + m[11] end
            for _, part in ipairs(c.parts) do
              if part.lo and part.node and mx > part.lo[1] - 0.03 and mx < part.hi[1] + 0.03 and my > part.lo[2] - 0.03 and my < part.hi[2] + 0.03
                and mz > part.lo[3] - 0.03 and mz < part.hi[3] + 0.03 then near = true break end
            end
            if near then count = count + 1 V[count] = { i, j } end
          end
        end
        if f % 384 == 381 then breathe() end
      end
      if count > 0 then
        local v, out = ac.VertexBuffer(count * 4), {}
        local to = v.raw
        for k = 1, count do
          local at = (k - 1) * 4
          for e = 0, 1 do
            local src = raw[V[k][e + 1]]
            local deep = 0.045
            for w = 0, 1 do
              to[at + e * 2 + w] = src
              local q = to[at + e * 2 + w]
              local x, y, z, a, b, g = src.pos.x, src.pos.y, src.pos.z, src.normal.x, src.normal.y, src.normal.z
              if m then
                x, y, z, a, b, g = x * m[0] + y * m[3] + z * m[6] + m[9], x * m[1] + y * m[4] + z * m[7] + m[10], x * m[2] + y * m[5] + z * m[8] + m[11],
                  a * m[0] + b * m[3] + g * m[6], a * m[1] + b * m[4] + g * m[7], a * m[2] + b * m[5] + g * m[8]
              end
              local l = max(1e-4, sqrt(a * a + b * b + g * g))
              q.pos.x, q.pos.y, q.pos.z = x - a / l * (0.002 + deep * w), y - b / l * (0.002 + deep * w), z - g / l * (0.002 + deep * w)
            end
          end
          -- the face of the fold looks along the panel, away from it or towards it: both sides are drawn
          local p, q, r = to[at].pos, to[at + 1].pos, to[at + 2].pos
          local ux, uy, uz, wx, wy, wz = q.x - p.x, q.y - p.y, q.z - p.z, r.x - p.x, r.y - p.y, r.z - p.z
          local X, Y, Z = uy * wz - uz * wy, uz * wx - ux * wz, ux * wy - uy * wx
          local l = max(1e-7, sqrt(X * X + Y * Y + Z * Z))
          for e = 0, 3 do to[at + e].normal.x, to[at + e].normal.y, to[at + e].normal.z = X / l, Y / l, Z / l end
          for _, t in ipairs({ 0, 1, 3, 0, 3, 2, 0, 3, 1, 0, 2, 3 }) do out[#out + 1] = at + t end
          if k % 128 == 127 then breathe() end
        end
        local bone = addBone(c, 'pli', paint.home or paint.ref, v, buffer(out), nil, 'shell')
        if bone then bone.solid = false end
      end
    end
  end
end

local function showBones(c, on)
  for _, mesh in ipairs(c.meshes) do
    if mesh.bone and not (mesh.wheel and on) then
      mesh.ref:setVisible(on)
      mesh.off = not on or nil
    elseif mesh.black then
      mesh.ref:setVisible(not on)
      if on then mesh.off = true elseif not mesh.fine or not c.opened then mesh.off = nil end
    end
  end
end

-- Built once, hidden until the first hit
local function addBones(c)
  outline(c)
  local S, o = c.size, c.outline
  if c.bones or not S or not o then return end
  c.bones = true
  hull(c)
  if not openKit() then return end
  local w0, zf, zr, H = S.W - 0.17, S.zf, S.zr, S.H
  local topF, topR = min(0.6 * H, max(0.5, o.topF - 0.06)), min(0.68 * H, max(0.5, o.topR - 0.06))
  local kx = w0 / REF.w
  local function edge(list, x)
    local a = min(1.19, abs(x)) * 10
    local i = floor(a)
    return list[i] + (list[i + 1] - list[i]) * (a - i)
  end
  local function nose(x) return min(S.F, max(edge(o.nose, x), zf + S.R + 0.05)) end
  local function tail(x) return max(S.B, min(edge(o.tail, x), zr - S.R - 0.05)) end
  local kf, kr = (S.F - zf) / (REF.F - REF.zf), (S.B - zr) / (REF.B - REF.zr)
  local function front(x, y, z)
    local X = x * kx
    local Z = z > REF.zf and zf + (z - REF.zf) * kf or zf + z - REF.zf
    local t = (z - 1.6) / (0.36 - 0.30 * (abs(x) / 0.9) ^ 2.3)
    if t > 0 then
      local mine, theirs = nose(X) - S.F, -0.30 * (abs(x) / 0.9) ^ 2.3 * kf
      Z = Z + min(1, t) * (mine - theirs)
    end
    if y > 0.445 then y = 0.445 + (y - 0.445) * (topF - 0.445) / (REF.topF - 0.445) end
    return X, y, Z
  end
  local function rear(x, y, z)
    local X = x * kx
    local Z = z < REF.zr and zr + (z - REF.zr) * kr or zr + z - REF.zr
    local t = (-1.6 - z) / (0.44 - 0.22 * (abs(x) / 0.9) ^ 2.3)
    if t > 0 then
      local mine, theirs = tail(X) - S.B, 0.22 * (abs(x) / 0.9) ^ 2.3 * kr
      Z = Z + min(1, t) * (mine - theirs)
    end
    if y > 0.475 then y = 0.475 + (y - 0.475) * (topR - 0.475) / (REF.topR - 0.475) end
    return X, y, Z
  end
  -- a model that comes with its own engine keeps it
  local crowdF, crowdR = 0, 0
  for _, mesh in ipairs(c.meshes) do
    if mesh.solid and mesh.lod == 1 and not mesh.bone and not mesh.made and not mesh.keep then
      local raw, m = (mesh.rest or mesh.verts).raw, mesh.m
      for i = 0, mesh.count - 1, 4 do
        local p = raw[i].pos
        local x, y, z = p.x, p.y, p.z
        if m then x, y, z = p.x * m[0] + p.y * m[3] + p.z * m[6] + m[9], p.x * m[1] + p.y * m[4] + p.z * m[7] + m[10], p.x * m[2] + p.y * m[5] + p.z * m[8] + m[11] end
        if abs(x) < 0.4 and y > 0.32 and y < 0.62 then
          if abs(z - zf) < 0.35 then crowdF = crowdF + 4 elseif z < zr - 0.1 and z > zr - 0.55 then crowdR = crowdR + 4 end
        end
        if i % 2048 == 0 then breathe() end
      end
    end
  end
  local fender, quarter = { 0.92 * w0, topF, zf + 0.1 }, { 0.92 * w0, topR, zr - 0.1 }
  for _, name in ipairs({ 'AV_poutre', 'AV_coque', 'AV_coque_m', 'AV_div' }) do place(c, name, front, 1, nil, nil, fender) end
  for _, name in ipairs({ 'AR_poutre', 'AR_coque', 'AR_coque_m', 'AR_div' }) do place(c, name, rear, -1, nil, nil, quarter) end
  local back = c.engine == 'back'
  if back or crowdF < 2500 then place(c, back and 'AV_cuve' or 'AV_moteur', front, 1, nil, nil, fender) end
  if not back then place(c, 'AR_echap', rear, -1, nil, nil, quarter) place(c, 'AR_coffre', rear, -1, nil, nil, quarter)
  elseif crowdR < 6000 then place(c, 'AR_moteur', rear, -1, nil, nil, quarter) end
  local a, b = zr + S.R + 0.28, zf - S.R - 0.12
  local function door(x, y, z) return x * S.W / 0.97, y * H / 1.30, a + (z + 0.61) / 1.38 * (b - a) end
  for s = 1, -1, -2 do place(c, 'PO', door, 0, nil, s < 0, { s * 0.9 * S.W, 0.5, (a + b) / 2 }) end
  for _, wheel in ipairs(c.wheels) do
    local s, top = wheel.x > 0 and 1 or -1, wheel.z > 0 and topF or topR
    local up = (top - 0.02 - wheel.y) / 0.36
    place(c, 'RO', function(x, y, z) return abs(wheel.x) + x * kx, wheel.y + (y > 0 and y * up or y), wheel.z + z end, nil, wheel, s < 0, fender)
  end
  relining(c, S)
  folds(c)
  makeShards(c, paintOf(c) and (paintOf(c).home or paintOf(c).ref), kit.by['AV_div~mat'])
  local n = 0
  for _, mesh in ipairs(c.meshes) do if mesh.bone then n = n + mesh.count end end
  say(string.format('mechanical kit fitted: %d vertices, engine at the %s%s', n, c.engine or '?', (crowdF >= 2500 and not back or back and crowdR >= 6000) and ', the model has its own' or ''))
end

local function dropBones(c)
  if not c.bones then return end
  c.bones = nil
  for i = #c.meshes, 1, -1 do
    local mesh = c.meshes[i]
    if mesh.bone then
      mesh.ref:dispose()
      table.remove(c.meshes, i)
    end
  end
end

-- Simplified models, only seen from afar: the part is cut out of them by place, once the rest is done
function tear(index, c, part)
  local plan = {}
  for _, mesh in ipairs(c.meshes) do
    if mesh.lod >= 2 and not mesh.keep and not mesh.off and not apart(part.box, mesh.box) then
      local taken, left = split(mesh, part, nil)
      if taken and #taken > 0 then plan[#plan + 1] = { mesh = mesh, left = left } end
    end
    breathe()
  end
  for _, change in ipairs(plan) do
    local mesh = change.mesh
    if #change.left > 0 then
      change.made = build((mesh.home or mesh.ref):getParent(), 'KAZE_' .. mesh.name, mesh, mesh.verts, buffer(change.left))
      change.made:setVisible(false)
    end
    breathe()
  end
  for _, change in ipairs(plan) do
    local mesh = change.mesh
    mesh.home = mesh.home or mesh.ref
    if mesh.ref ~= mesh.home then mesh.ref:dispose() end
    mesh.home:setVisible(false)
    if change.made then
      change.made:setVisible(true)
      mesh.ref = change.made
    else
      mesh.ref, mesh.off = mesh.home, true
    end
  end
end

-- The wheel rolls away, and the broken suspension behind it shows
local function loseWheel(index, c, wheel, force, brakes, shock)
  if wheel.gone or not wheel.fly then return end
  wheel.gone = true
  local world = plain(wheel.node:getWorldTransformationRaw())
  for _, f in ipairs(wheel.flat) do
    if f.tyre or brakes then
      f.ref:alterVertices(f.flat)
      if f.rubber then f.ref:setVisible(false) end   -- the tyre shader inflates even a flattened tyre
      f.folded = true
    end
  end
  if wheel.skin and wheel.skin.node then
    wheel.skin.node:setVisible(false)
    for _, sheet in ipairs(wheel.skin.sheets) do sheet.off = true end
  end
  if brakes then
    for _, mesh in ipairs(c.meshes) do if mesh.wheel == wheel then mesh.ref:setVisible(true) mesh.off = nil end end
  end
  local half = wheel.half
  if wheel.pieces > 0 then
    local _, p = placed(c, wheel.x, wheel.y, wheel.z)
    local R = { world[0], world[1], world[2], world[3], world[4], world[5], world[6], world[7], world[8] }
    local C = placed(c, 0, 0, 0)
    local v, w = thrown(index, C, wheel.x * 1.6, wheel.z * 0.3, force, shock)
    -- it keeps rolling
    local roll = (v[1] * C[7] + v[2] * C[8] + v[3] * C[9]) / max(0.2, half[2])
    w = { C[1] * roll + w[1] * 0.3, C[2] * roll + w[2] * 0.3, C[3] * roll + w[3] * 0.3 }
    launch('roue ' .. wheel.id, wheel.fly, wheel.flyMatrix, half, R, p, v, w, true)
  end
  c.far = c.far or {}
  c.far[#c.far + 1] = {
    name = 'roue ' .. wheel.id, box = { wheel.x - 0.25, -1, wheel.z - 0.45, wheel.x + 0.25, 0.9, wheel.z + 0.45 },
    inside = function(x, y, z)
      local dy, dz = y - wheel.y, z - wheel.z
      return abs(x - wheel.x) < 0.2 and dy * dy + dz * dz < half[2] * half[2] * 1.05
    end }
  say(string.format('car %d: lost wheel %s (%d pieces%s)', index, wheel.id, wheel.pieces, brakes and ', suspension too' or ''))
end

----------------------------------------------------------------------------------------------------
-- What the damage does to the car. Three things can fail: what cools and drives it, what holds and
-- steers the wheels, and what lights the road. The game only lets an app touch the physics on tracks
-- that allow it: Paddock opens that door for solo races, never online.

local WHEELS = { LF = 0, RF = 1, LR = 2, RR = 3 }
local AIR = { [1] = 0.10, [2] = 0.05, [3] = 0.26, [10] = 0.05, [13] = 0.28, [6] = 0.03, [7] = 0.03, [8] = 0.02, [9] = 0.02, [11] = 0.03, [12] = 0.03 }
local pull = 0
local lamp = { lights = {} }
local how = { over = nil, kill = ini:get('CRASH', 'NOKILL', 0) ~= VERSION }

local function allowed()
  local ok, yes = pcall(physics.allowed)
  return ok and yes == true
end

local function share(a, b, x) return max(0, min(1, (x - a) / (b - a))) end

-- Where the engine sits and which wheels it turns. The name comes first: the weight balance alone is not
-- enough, many mods keep it near the middle whatever the car.
local BEHIND = { 'porsche', '911', 'cayman', 'boxster', 'ferrari', 'lambo', 'huracan', 'aventador', 'mclaren', 'lotus', 'pagani',
  'koenigsegg', 'bugatti', 'audi.*r8', 'nsx', 'mr2', 'alpine', 'corvette.*c8', 'ford.*gt40', 'ford[_ ]gt[^r]', 'maserati.*mc[12]', 'alfa.*4c',
  'stratos', 'radical', 'x%-?bow', 'formula', 'tatuus' }
local AHEAD = { 'panamera', 'cayenne', 'macan', 'taycan', '924', '928', '944', '968', 'urus', '812', '599', 'f12', 'california',
  'portofino', 'roma', '550', '575', '612', 'gtc4', 'purosangue', '250', '275', '365' }
function layout(c, index)
  index = index or 0
  if c.engine then return end
  c.engine, c.drive = 'front', 'RWD'
  local name, cg, known = '', 0.5, 'weight'
  pcall(function()
    name = table.concat({ ac.getCarID(index) or '', ac.getCarName(index) or '', ac.getCarBrand(index) or '' }, ' '):lower() .. ' '
    for _, k in ipairs(BEHIND) do if name:find(k) then c.engine, known = 'back', 'name' break end end
    if known == 'name' then for _, k in ipairs(AHEAD) do if name:find(k) then c.engine = 'front' break end end end
  end)
  pcall(function()
    cg = tonumber(ac.INIConfig.carData(index, 'suspensions.ini'):get('BASIC', 'CG_LOCATION', 0.5)) or 0.5
    if known == 'weight' and cg < 0.47 then c.engine = 'back' end
    c.drive = tostring(ac.INIConfig.carData(index, 'drivetrain.ini'):get('TRACTION', 'TYPE', 'RWD')):upper()
  end)
  say(string.format('engine: %s (by %s, front weight %.2f), %s', c.engine, known, cg, c.drive))
end

-- c.front, c.back: how much each end has been crushed, in metres, all hits together
local function diagnose(c)
  layout(c)
  local f, b, gone, m = c.front or 0, c.back or 0, {}, c.mech or {}
  c.mech = m
  for _, part in ipairs(c.parts or {}) do if part.gone then gone[part.slot] = true end end
  m.leak = share(0.1, 0.4, f)                          -- the radiators sit right behind the bumper
  if gone[1] and f > 0.05 then m.leak = max(m.leak, 0.3) end
  m.hurt = share(0.12, 0.5, c.engine == 'front' and f or b)
  m.lost, m.steer, m.undriven = 0, 0.6 * share(0.32, 0.55, f), false
  for _, wheel in ipairs(c.wheels or {}) do
    if wheel.gone then
      m.lost = m.lost + 1
      local front = wheel.z > 0
      if front then m.steer = m.steer >= 0.55 and 1 or max(m.steer, 0.55) end
      if c.drive ~= (front and 'RWD' or 'FWD') and c.drive:sub(1, 3) ~= 'AWD' then m.undriven = true end
    end
  end
  if f > 0.58 then m.steer = 1 end
  if not m.dead then
    if c.cut then m.dead = 'COUPE-CIRCUIT'             -- a big shock cuts the fuel, as on a real car
    elseif m.hurt >= 1 then m.dead = 'MOTEUR CASSE'
    elseif f > 0.6 or b > 0.65 then m.dead = 'CHASSIS PLIE' end
  end
  m.stuck = m.dead ~= nil or m.undriven or m.lost >= 2
end

-- For the dashboard: 17 digits (0 fine, 1 bent, 2 hanging, 3 lost), P if the physics follow,
-- then water temperature, 1 if the car can't move any more, and what is broken in words
local function report(c)
  local d, words = {}, {}
  for i = 1, 17 do d[i] = 0 end
  for _, part in ipairs(c.parts or {}) do
    d[part.slot] = part.gone and 3 or part.hang and 2 or part.stress > part.need * 0.25 and 1 or 0
  end
  for _, wheel in ipairs(c.wheels or {}) do
    d[14 + WHEELS[wheel.id]] = wheel.gone and 3 or (wheel.bent or (wheel.mount or 0) > 0.2) and 1 or 0
  end
  local on, m = cfg.phys and allowed(), c.mech
  if m and c.felt then
    if m.dead then words[#words + 1] = m.dead elseif m.hurt > 0.15 then words[#words + 1] = 'MOTEUR ABIME' end
    if (m.T or 0) > 112 and m.dead ~= 'SURCHAUFFE' then words[#words + 1] = 'SURCHAUFFE'
    elseif m.leak > 0.2 then words[#words + 1] = 'RADIATEUR PERCE' end
    if m.undriven then words[#words + 1] = 'TRANSMISSION CASSEE' end
    if m.steer > 0 then words[#words + 1] = m.steer >= 1 and 'DIRECTION CASSEE' or 'DIRECTION FAUSSEE' end
  end
  if lamp.tailHurt then words[#words + 1] = 'FEUX ARRIERE CASSES' end
  local l, r = lamp[1], lamp[-1]
  if l or r then words[#words + 1] = l and r and 'PHARES CASSES' or l and 'PHARE GAUCHE CASSE' or 'PHARE DROIT CASSE' end
  ac.store('kaze.damage', string.format('%s%s|%d|%d|%s', table.concat(d), on and 'P' or '-',
    floor(m and c.felt and m.T or 0), m and c.felt and m.stuck and 1 or 0, table.concat(words, ';')))
end

function feel(c)
  for s = 1, -1, -2 do
    for _, part in ipairs(c.parts or {}) do if part.slot == (s > 0 and 11 or 12) and (part.gone or part.hang) then lamp[s] = true end end
    if ((c.lampHurt or {})[s] or 0) > 0.08 then lamp[s] = true end
  end
  if (c.back or 0) > 0.3 then lamp.tailHurt = true end
  if (c.back or 0) > 0.15 then for _, part in ipairs(c.parts or {}) do if part.slot == 2 and part.gone then lamp.tailHurt = true end end end
  if not cfg.phys or not allowed() then report(c) return end
  begin('phys', true)
  c.felt = true
  diagnose(c)
  local m, air, steer = c.mech, 1, 0
  for _, part in ipairs(c.parts or {}) do
    local k = AIR[part.slot] or 0
    if part.gone then air = air - k elseif part.hang then air = air - k * 0.5 end
  end
  for _, wheel in ipairs(c.wheels or {}) do
    local id, side = WHEELS[wheel.id], wheel.x > 0 and -1 or 1
    local stress = (wheel.stress or 0) + 0.3 * max(0, (wheel.mount or 0) - 0.08)
    local front = id < 2
    if wheel.gone then
      physics.setGripDecrease(0, id, 0.5)
      if not wheel.blown then wheel.blown = true c.blown = true physics.blowTyres(0, id) end
      if front then steer = steer + 0.08 * side end
    elseif stress > 0.01 then
      physics.setGripDecrease(0, id, min(0.45, stress * 3.5))
      if front then steer = steer + min(0.07, stress * 0.6) * side end
    end
  end
  physics.setAirDensityMultiplier(0, max(0.45, air))
  physics.setCarRestrictor(0, 100 * m.hurt)
  pull = steer
  report(c)
  say(string.format('physics: front %.2f, back %.2f | air %.2f, pull %.2f, leak %.2f, engine hurt %.2f, steering lost %.2f, wheels lost %d, %s',
    c.front or 0, c.back or 0, air, steer, m.leak, m.hurt, m.steer, m.lost, m.dead or m.stuck and 'no drive' or 'runs'))
end

-- Pedals the wreck presses by itself. Clutch: 0 lets the engine spin for nothing.
local function pedals(brake, clutch)
  if how.over == nil then how.over = ac.overrideCarControls(0) or false end
  if how.over and how.works ~= false then
    how.over.brake, how.over.clutch = brake, clutch
  else
    if brake > 0 then physics.forceUserBrakesFor(0.1, max(brake, physics.getCarInputControls().brake)) end
    if clutch < 1 then physics.forceUserClutchFor(0.1, clutch) end
  end
  how.held = brake > 0 or clutch < 1
end

local function runMechanics(dt)
  local c = cars[0]
  local m = c and c.felt and c.mech
  if not m or m.pause then return end
  local car = ac.getCar(0)
  local limit = car.rpmLimiter > 1000 and car.rpmLimiter or 8000
  local v = car.speedKmh / 3.6
  -- water runs out, the engine heats up: faster when pushed
  if m.leak > 0 and not m.dead then
    m.T = m.T or max(88, min(105, car.waterTemperature))
    m.T = min(140, m.T + m.leak * (0.35 + 1.5 * car.gas * min(1, car.rpm / limit)) * dt)
    m.wait = (m.wait or 0) - dt
    if m.wait <= 0 then
      m.wait = 0.4
      physics.setWaterTemperature(0, m.T)
      report(c)
    end
    if m.T >= 130 then
      m.dead, m.stuck = 'SURCHAUFFE', true
      say('engine dead: overheated')
      report(c)
    end
  end
  local power = 1 - 0.7 * max(m.hurt, share(112, 130, m.T or 0))
  if m.dead and not m.killed then
    m.killed = true
    c.blown = true
    if how.kill then physics.setCarEngineLife(0, 0) end
    physics.setEngineStallEnabled(0, true)
  end
  if m.dead then
    if car.rpm > 30 then physics.setEngineRPM(0, max(0, car.rpm - 5000 * dt)) end
  elseif power < 0.97 and car.rpm > limit * (0.3 + 0.7 * power) then
    physics.setEngineRPM(0, limit * (0.3 + 0.7 * power) * 0.96)
  end
  -- a missing corner scrapes the road, a missing pair stops the car
  local drag = m.lost >= 2 and 0.65 or m.lost == 1 and (v > 14 and 0.3 or 0.1) or m.stuck and 0.04 or 0
  if v < 0.5 then drag = 0 end
  if drag > 0 or m.stuck or how.held then pedals(drag, m.stuck and 0 or 1) end
  if m.lost > 0 then
    for _, wheel in ipairs(c.wheels) do if wheel.gone then physics.setWheelAngularVelocity(0, WHEELS[wheel.id], 0) end end
  end
  if m.steer > 0 then physics.overrideUserSteering(pull, m.steer) m.steered = true
  elseif pull ~= 0 then physics.offsetUserSteering(pull) end
end

local function feelNothing(c, full)
  pull = 0
  local m = c.mech
  c.mech, c.front, c.back, c.cut, c.lampHurt = nil, 0, 0, nil, nil
  lamp[1], lamp[-1], lamp.tailHurt = nil, nil, nil
  if not c.felt then return end
  c.felt = nil
  if not allowed() then return end
  physics.setGripDecrease(0, ac.Wheel.All, 0)
  physics.setAirDensityMultiplier(0, 1)
  physics.setCarRestrictor(0, 0)
  physics.offsetUserSteering(0)
  if m and m.steered then physics.overrideUserSteering(0, 0) end
  if how.held then pedals(0, 1) end
  if m and m.killed then
    physics.setEngineStallEnabled(0, false)
    if how.kill then physics.setCarEngineLife(0, 1000) end
  end
  if m and m.T then physics.setWaterTemperature(0, 85) end
  if full or c.blown then     -- new tyres, new engine
    c.blown = nil
    local car = ac.getCar(0)
    physics.resetCarState(0, max(0.05, min(1, car.fuel / max(1, car.maxFuel))))
  end
end

-- Where the headlights really are: the front meshes whose name or material speaks of light. Mods rarely
-- agree on names, so a place that suits most cars is kept when nothing answers.
local LAMPY = { 'headl', 'light', 'lamp', 'phare', 'hdl', 'emiss', 'xenon', 'glow', 'led' }
local function findLamps(c)
  local S = c.size
  if not S or c.lens then return end
  local lens = {}
  for s = 1, -1, -2 do
    local n, sx, sy, sz = 0, 0, 0, 0
    for _, mesh in ipairs(c.meshes) do
      local box = mesh.box
      if mesh.lod == 1 and not mesh.made and not mesh.bone and box and box[6] > 0.45 * S.F and box[2] > 0.25 * S.H and (box[4] - box[1]) * (box[5] - box[2]) * (box[6] - box[3]) < 1.2 then
        local name = (mesh.name .. ' ' .. (mesh.ref:materialName() or '')):lower()
        local fits = false
        for _, k in ipairs(LAMPY) do if name:find(k, 1, true) then fits = true break end end
        if fits and not name:find('fog') and not name:find('licen') then
          local raw, m = (mesh.rest or mesh.verts).raw, mesh.m
          for i = 0, mesh.count - 1, 3 do
            local p = raw[i].pos
            local x, y, z = p.x, p.y, p.z
            if m then
              x, y, z = p.x * m[0] + p.y * m[3] + p.z * m[6] + m[9], p.x * m[1] + p.y * m[4] + p.z * m[7] + m[10],
                p.x * m[2] + p.y * m[5] + p.z * m[8] + m[11]
            end
            if x * s > 0.3 * S.W and z > 0.5 * S.F and y > 0.33 * S.H and y < 0.75 * S.H then
              n, sx, sy, sz = n + 1, sx + x, sy + y, sz + z
            end
          end
        end
      end
    end
    lens[s] = n > 12 and { sx / n, sy / n, sz / n } or { s * 0.66 * S.W, 0.5 * S.H, S.F - 0.3 }
    lens[s].found = n > 12
  end
  c.lens = lens
  say(string.format('headlights: left %.2f %.2f %.2f, right %.2f %.2f %.2f%s', lens[1][1], lens[1][2], lens[1][3],
    lens[-1][1], lens[-1][2], lens[-1][3], lens[1].found and '' or ' (guessed)'))
end

-- Broken headlights light nothing. The game has one switch for both beams, another for the daytime lights
-- and one for the high beams, never one per side: once a lamp is broken all three stay off, and the lamp
-- that is left gets its own beam, and enough light behind its glass to look lit.
local function runLamps(dt)
  local c = cars[0]
  if not c or not c.size then return end
  local car = ac.getCar(0)
  local tail = lamp.tailHurt == true
  if tail ~= (lamp.tail == true) then
    begin('light', true)
    lamp.tail = tail
    ac.setBrakingLightsThreshold(tail and 2 or 0.01)
  end
  if not (lamp[1] or lamp[-1]) then
    if lamp.active then
      for s, set in pairs(lamp.lights) do for _, light in ipairs(set) do light:dispose() end lamp.lights[s] = nil end
      lamp.active = nil
      ac.setDaytimeLights(true)
      if lamp.want then ac.setHeadlights(true) end
    end
    return
  end
  if not lamp.active then
    begin('light', true)
    lamp.active, lamp.want, lamp.off, lamp.wait, lamp.day = true, car.headlightsActive, false, 0, 0
    say('headlights: ' .. (lamp[1] and 'left ' or '') .. (lamp[-1] and 'right ' or '') .. 'broken')
  end
  lamp.wait, lamp.day = lamp.wait - dt, lamp.day - dt
  if lamp.day <= 0 then
    lamp.day = 0.5
    ac.setDaytimeLights(false)
    ac.setHighBeams(false)
  end
  if car.headlightsActive then
    if lamp.wait <= 0 then
      if lamp.off then lamp.want = not lamp.want lamp.off = false end     -- the driver pressed the button
      ac.setHeadlights(false)
      lamp.wait = 0.2
    end
  else
    lamp.off = true
  end
  for s = 1, -1, -2 do
    local set, need = lamp.lights[s], lamp.want and not lamp[s]
    if need and not set then
      begin('light', true)
      local lens = c.lens and c.lens[s] or { s * 0.66 * c.size.W, 0.5 * c.size.H, c.size.F - 0.3 }
      local beam, glow = ac.LightSource(ac.LightType.Regular), ac.LightSource(ac.LightType.Regular)
      beam:linkTo(c.body)
      beam.position = vec3(lens[1], lens[2], c.size.F - 0.05)
      beam.direction = vec3(-s * 0.02, -0.09, 1)
      beam.color = rgb(6, 5.8, 5.5)
      beam.range, beam.rangeGradientOffset = 60, 0.1
      beam.spot, beam.spotSharpness = 62, 0.4
      beam.fadeAt, beam.fadeSmooth = 400, 60
      glow:linkTo(c.body)
      glow.position = vec3(lens[1] * 1.01, lens[2] + 0.02, lens[3] + 0.1)
      glow.direction = vec3(0, 0, -1)
      glow.color = rgb(30, 30, 32)
      glow.range, glow.rangeGradientOffset = 0.42, 0
      glow.spot, glow.spotSharpness = 170, 0
      glow.fadeAt, glow.fadeSmooth = 120, 30
      lamp.lights[s] = { beam, glow }
    elseif set and not need then
      for _, light in ipairs(set) do light:dispose() end
      lamp.lights[s] = nil
    end
  end
end

-- First solo race of a version: every physics call once, at a standstill, then back to normal. What
-- does not answer as expected is not used.
local function physTest(c)
  if not cfg.phys or not allowed() then return end
  say('self-test: physics')
  begin('phys')
  test.goal, test.probe = 1, true
  local car = ac.getCar(0)
  local function rest(n) for _ = 1, n do coroutine.yield() end end
  c.felt, c.mech = true, { pause = true, steered = true, T = 90, killed = true, leak = 0, hurt = 0, steer = 0 }
  layout(c)
  physics.setGripDecrease(0, 0, 0.1)
  physics.setAirDensityMultiplier(0, 0.95)
  physics.setCarRestrictor(0, 5)
  physics.offsetUserSteering(0.01)
  physics.overrideUserSteering(0, 0.2)
  physics.setWaterTemperature(0, 90)
  physics.setWheelAngularVelocity(0, 0, 0)
  rest(20)
  pedals(0.5, 0)
  rest(25)
  say(string.format('self-test: own brake %.2f, clutch %.2f, override %s', car.brake, car.clutch, tostring(how.over ~= false)))
  if how.over and car.brake < 0.3 then
    how.over.brake, how.over.clutch = 0, 1
    how.works = false
    pedals(0.5, 0)
    rest(25)
    say(string.format('self-test: forced brake %.2f, clutch %.2f', car.brake, car.clutch))
  end
  pedals(0, 1)
  physics.setEngineStallEnabled(0, true)
  physics.setEngineRPM(0, 0)
  physics.setCarEngineLife(0, 0)
  physics.blowTyres(0, 0)
  c.blown = true
  rest(30)
  local life = car.engineLifeLeft
  say(string.format('self-test: engine off, life %.0f, %.0f rpm', life, car.rpm))
  feelNothing(c, true)
  rest(60)
  say(string.format('self-test: engine back, life %.0f, %.0f rpm, tyre blown %s', car.engineLifeLeft, car.rpm, tostring(car.wheels[0].isBlown)))
  if car.engineLifeLeft < 500 then
    how.kill = false
    save('NOKILL', VERSION)
    say('self-test: the engine does not come back, it will never be broken for good')
  end
  clearNote()
  save('PHYS_TESTED', TESTS)
  pcall(report, c)
  test.probe = nil
  say('self-test: physics ok')
end

-- What comes off, decided and shown at once
local function loseParts(index, c, d, speed, shock)
  if not c.parts then return end
  if not cfg.parts or not c.split then if index == 0 then feel(c) end return end
  local names = {}
  local loud = speed > 9
  for _, part in ipairs(c.parts) do
    if not part.gone and part.node then
      local worst = 0
      for i = 1, #part.at, 3 do
        local dx, dy, dz = dent(d, part.at[i], part.at[i + 1], part.at[i + 2])
        if d.ends then                               -- a shell out of shape pulls on what is bolted to it, but less than the blow
          local a, b, e = sway(d, part.at[i], part.at[i + 1], part.at[i + 2])
          dx, dy, dz = dx + 0.3 * a, dy + 0.3 * b, dz + 0.3 * e
        end
        worst = max(worst, sqrt(dx * dx + dy * dy + dz * dz))
      end
      if part.name == 'aileron' and speed > 13 then worst = max(worst, (speed - 9) * 0.03) end
      part.stress = part.stress + worst
      local ratio = part.none and 0 or part.stress * cfg.force ^ 0.5 / part.need
      if ratio > (loud and 0.72 or 1) then
        leave(index, c, part, speed, shock)
        names[#names + 1] = part.name
      elseif ratio > 0.45 and not part.hang and part.hinge then
        hang(c, part, d.cx)
        say(string.format('car %d: hanging: %s', index, part.name))
      end
    end
  end
  for _, wheel in ipairs(c.wheels) do
    if not wheel.gone then
      local dx, dy, dz = dent(d, wheel.x + (wheel.x > 0 and 0.12 or -0.12), wheel.y, wheel.z)
      wheel.stress = (wheel.stress or 0) + sqrt(dx * dx + dy * dy + dz * dz)
      local near = (wheel.x - d.cx) ^ 2 + (wheel.z - d.cz) ^ 2 < 1.7
      if near and speed > 22 then wheel.stress = wheel.stress + (speed - 22) * 0.008 end
      -- what the wheel is bolted to: once the end of the car is crushed, or stripped, it lets go
      local grip = 0
      if d.nz * wheel.z < 0 and abs(d.nz) > 0.5 then
        grip = math.exp(-((d.cx - wheel.x) / 0.8) ^ 2)
        if d.r0 > 0.5 then grip = max(0.6, grip) end
      elseif abs(d.nx) > 0.5 and d.nx * wheel.x < 0 then
        grip = 1.2 * math.exp(-((d.cz - wheel.z) / 0.7) ^ 2)
      end
      wheel.mount = (wheel.mount or 0) + d.D * grip
      local hold = 0.4
      for _, part in ipairs(c.parts) do
        if part.gone and wheel.z > 0 and (part.slot == 1 or part.slot == (wheel.x > 0 and 11 or 12)) then hold = hold - 0.07 end
        if part.gone and wheel.z < 0 and part.slot == 2 then hold = hold - 0.1 end
      end
      if wheel.stress > 0.085 / cfg.force ^ 0.5 or grip > 0.3 and wheel.mount > hold then
        loseWheel(index, c, wheel, speed, wheel.stress > 0.12 or speed > 14, shock)
        names[#names + 1] = 'une roue'
      end
    end
  end
  if index == 0 then feel(c) end
  if #names > 0 then status = 'Perdu : ' .. table.concat(names, ', ') .. '.' end
end

local function refit(c)
  for _, part in ipairs(c.parts or {}) do
    if part.node then
      part.node:setVisible(false)
      part.fly:setVisible(false)
      setMatrix({ matrix = part.matrix, R = { 1, 0, 0, 0, 1, 0, 0, 0, 1 }, p = { part.X, part.Y, part.Z } })
    end
    part.gone, part.hang, part.stress = nil, nil, 0
  end
  for _, wheel in ipairs(c.wheels or {}) do
    if wheel.fly then wheel.fly:setVisible(false) end
    if wheel.skin and wheel.skin.node then wheel.skin.node:setVisible(false) end
    for _, f in ipairs(wheel.flat or {}) do if f.folded then f.ref:alterVertices(f.kept) if f.rubber then f.ref:setVisible(true) end f.folded = nil end end
    wheel.gone, wheel.blown, wheel.stress, wheel.mount = nil, nil, 0, 0
  end
  if c.bones then showBones(c, false) end
  for _, mesh in ipairs(c.meshes) do
    if mesh.home then                                -- simplified models are cut on the spot, not in advance
      if mesh.ref ~= mesh.home then mesh.ref:dispose() end
      mesh.ref = mesh.home
      mesh.ref:setVisible(true)
      mesh.home, mesh.lost, mesh.off = nil, nil, nil
    end
  end
  if c.opened then
    c.opened = nil
    for _, mesh in ipairs(c.meshes) do
      if mesh.fine then mesh.off = nil mesh.ref:setVisible(true)
      elseif mesh.made then mesh.off = true if not mesh.part then mesh.ref:setVisible(false) end end
    end
  end
  c.far, c.lean, c.bare = nil, nil, nil
end

local function repairCar(index, full)
  local c = cars[index]
  if not c or not c.meshes then return end
  if c.root then refit(c) end
  if index == 0 then pcall(feelNothing, c, full) end
  local all = {}
  for _, mesh in ipairs(c.meshes) do all[#all + 1] = mesh end
  for _, wheel in ipairs(c.wheels or {}) do
    wheel.bent = nil
    for _, mesh in ipairs(wheel.meshes) do all[#all + 1] = mesh end
  end
  for _, mesh in ipairs(all) do
    if mesh.rest and mesh.dirty then
      copyVertices(mesh.verts.raw, mesh.rest.raw, mesh.count)
      mesh.ref:alterVertices(mesh.verts)
      if mesh.air then mesh.air:alterVertices(mesh.verts) end
      if mesh.px then for i = 1, mesh.pn do mesh.px[i], mesh.py[i], mesh.pz[i] = mesh.qx[i], mesh.qy[i], mesh.qz[i] end end
      mesh.dirty = nil
    end
  end
  c.hits = 0
  if index == 0 then pcall(report, c) end
end

-- Depth of the outermost metal near the contact, ignoring the odd aerial
local function depths(px, py, pz, n, d, reach, bins)
  local seen = 0
  local cx, cy, cz, nx, ny, nz = d.cx, d.cy, d.cz, d.nx, d.ny, d.nz
  for i = 1, n do
    local rx, ry, rz = px[i] - cx, py[i] - cy, pz[i] - cz
    local a = rx * nx + ry * ny + rz * nz
    local lx, ly, lz = rx - a * nx, ry - a * ny, rz - a * nz
    if lx * lx + ly * ly + lz * lz < reach then
      local b = floor((a + 6) * 50)
      if b >= 0 and b < 600 then bins[b] = bins[b] + 1 seen = seen + 1 end
    end
  end
  return seen
end

local BINS = {}
local function outermost(c, d, reach, before)
  local seen = 0
  for b = 0, 599 do BINS[b] = 0 end
  for _, mesh in ipairs(c.meshes) do
    if mesh.px and (mesh.solid or mesh.bone) then
      if before then
        if not mesh.bone then seen = seen + depths(mesh.qx, mesh.qy, mesh.qz, mesh.pn, d, reach * reach, BINS) end
      elseif not mesh.off or mesh.made and not c.opened then
        seen = seen + depths(mesh.px, mesh.py, mesh.pz, mesh.pn, d, reach * reach, BINS)
      end
    end
  end
  if seen < 12 then return nil end
  local need, sum = max(3, seen * 0.004), 0
  for b = 0, 599 do
    sum = sum + BINS[b]
    if sum >= need then return b / 50 - 6 end
  end
end

-- Can this mesh be reached by the dent at all? (margin: what earlier hits may have moved)
local function within(d, b)
  if d.ends then return true end
  local x, y, z = (b[1] + b[4]) / 2 - d.cx, (b[2] + b[5]) / 2 - d.cy, (b[3] + b[6]) / 2 - d.cz
  local ex, ey, ez = (b[4] - b[1]) / 2, (b[5] - b[2]) / 2, (b[6] - b[3]) / 2
  local a = x * d.nx + y * d.ny + z * d.nz
  local e = ex * abs(d.nx) + ey * abs(d.ny) + ez * abs(d.nz)
  if a - e - 0.85 > d.s0 + d.L then return false end
  local lx, ly, lz = x - a * d.nx, y - a * d.ny, z - a * d.nz
  local r = sqrt(ex * ex + ey * ey + ez * ez)
  return sqrt(lx * lx + ly * ly + lz * lz) - r - 0.4 < d.r1
end

local trace = false

-- The shape of the damage. speed: m/s lost along n. n: push direction in car space. wall: flat (wide) or another car (local)
local function shape(c, cx, cy, cz, nx, ny, nz, speed, wall)
  local limit = nz * nz * 0.62 + nx * nx * 0.30 + ny * ny * 0.2
  local D = min(limit * min(1.4, max(1, cfg.force)), 0.031 * (speed - MIN_HIT * 0.6) * cfg.force)
  if D < 0.012 then return nil end
  local h = sqrt(nx * nx + nz * nz)
  local d = {
    cx = cx, cy = cy, cz = cz, nx = nx, ny = ny, nz = nz,
    tx = h > 0.01 and nz / h or 1, tz = h > 0.01 and -nx / h or 0,
    D = D, L = max(0.35 + 0.5 * abs(nz), 2.3 * D),
    r0 = wall and 0.9 or 0.35, r1 = wall and 2.2 or 1.2, floor = 0.07,
    hubs = c.wheels, fold = abs(nz) > 0.6 and speed > 7, wrinkle = min(0.014, 0.055 * D),
  }
  phases(d)
  d.s0 = outermost(c, d, wall and 1.1 or 0.8, false)
  if not d.s0 then say('no metal near the contact') return nil end
  if (c.hits or 0) > 0 then                          -- crushed metal is stiff: the same corner can't fold forever
    local first = outermost(c, d, wall and 1.1 or 0.8, true) or d.s0
    D = max(min(D, 0.025), min(D * 0.6, limit * 1.25 - (d.s0 - first)))
    d.D, d.L, d.wrinkle = D, max(0.35 + 0.5 * abs(nz), 2.3 * D), min(0.014, 0.055 * D)
    if d.s0 - first > 0.2 then d.fold = false end
  end
  -- the whole shell: how much is left to give decreases with every hit
  local S = c.size
  local e = min(1.3, max(0, (speed - 3) / 15)) * cfg.force ^ 0.5 / (1 + (c.lean or 0) * 0.7)
  if S and e > 0.04 then
    c.lean = (c.lean or 0) + e
    local r = function() return math.random() * 2 - 1 end
    local off = max(-1, min(1, cx / (0.62 * S.W)))
    local straight = abs(nz) > 0.55
    d.ends = straight and (nz < 0 and 1 or -1) or 0
    d.W, d.H = S.W, S.H
    d.zp = straight and (d.ends > 0 and S.zf - 0.55 or -(S.zr + 0.55)) or 0
    d.zl = max(0.5, (d.ends > 0 and S.F or -S.B) - d.zp)
    d.zb = d.ends > 0 and -S.zr or S.zf
    -- one side gives more than the other: the nose turns to the side that was hit, and is pushed by what it slid along
    d.yaw = e * (0.24 * off + 0.24 * nx + 0.06 * r())
    d.pitch = e * (0.05 * r() - 0.10)
    d.twist = e * (-0.085 * off * (straight and 1 or 0) + 0.035 * r()) * (straight and 1 or 1.6)
    d.squash = e * 0.13
    d.bow = straight and 0 or e * 0.40 * nx
    d.roof = e * (0.075 + 0.04 * math.random()) * (straight and 1 or 1.3)
    d.rz, d.rx = r() * 0.25 - 0.1, -0.2 * nx * S.W + r() * 0.1
    d.warp = 0.010 + 0.042 * e
  end
  return d
end

-- The metal follows, nearest panels first. A few milliseconds per frame.
local STEP = 1024
local function bendMesh(d, mesh)
  local raw, rest, m, any = mesh.verts.raw, mesh.rest.raw, mesh.m, 0
  d.calm = mesh.solid and 1 or mesh.bone and 0.8 or 0.3
  mesh.dirty = true
  for from = 0, mesh.count - 1, STEP do
    any = any + bendRange(d, raw, rest, m, from, min(mesh.count, from + STEP) - 1, 0.85)
    breathe()
  end
  if mesh.px then probe(mesh) end
  return any
end

local function bendCar(index, c, d, gone, speed)
  local list, far, touched = {}, {}, 0
  for _, part in ipairs(gone) do
    for _, sheet in ipairs(part.sheets) do if sheet.air then list[#list + 1] = { sheet, -1 } end end
  end
  for _, mesh in ipairs(c.meshes) do
    if not mesh.off and within(d, mesh.box) then
      if mesh.lod == 1 then
        local b = mesh.box
        local x, y, z = max(b[1], min(b[4], d.cx)) - d.cx, max(b[2], min(b[5], d.cy)) - d.cy, max(b[3], min(b[6], d.cz)) - d.cz
        list[#list + 1] = { mesh, sqrt(x * x + y * y + z * z) + (mesh.keep and not mesh.bone and 3 or 0) + mesh.count * 0.00001 }
      else far[#far + 1] = mesh end
    end
  end
  table.sort(list, function(a, b) return a[2] < b[2] end)
  for _, item in ipairs(list) do
    local mesh = item[1]
    if not mesh.rest then mesh.rest = second(mesh.ref, mesh.count) end
    if trace then say(string.format('  mesh %s, %d vertices', mesh.name, mesh.count)) end
    local any = bendMesh(d, mesh)
    if any > 0 then
      touched = touched + any
      if mesh.part and mesh.part.gone then if mesh.air then mesh.air:alterVertices(mesh.verts) end
      else mesh.ref:alterVertices(mesh.verts) end
    end
  end
  bendWheels(c, d)
  say(string.format('car %d: bent, %d vertices in %d meshes', index, touched, #list))
  -- the simplified models used from far away come last
  for _, mesh in ipairs(far) do
    if not mesh.rest then mesh.rest = second(mesh.ref, mesh.count) end
    if bendMesh(d, mesh) > 0 then mesh.ref:alterVertices(mesh.verts) end
  end
  while c.far and #c.far > 0 do tear(index, c, table.remove(c.far, 1), speed, true, 2) end
end

-- One shock. Everything that has to be seen at once happens here, in the frame of the impact.
local function crushCar(index, cx, cy, cz, nx, ny, nz, speed, wall, shock)
  local c = cars[index]
  if c.state ~= 'ready' then return end
  local from = os.preciseClock()
  local d = shape(c, cx, cy, cz, nx, ny, nz, speed, wall)
  if not d then return end
  local D = d.D
  begin('car')
  status = ''
  -- which end takes it: head-on all of it, a corner its share, a door none
  local front, back = nz < -0.5 and 1 or 0, nz > 0.5 and 1 or 0
  if c.size and front + back == 0 then
    if cz > c.size.zf then front = 0.35 + 1.3 * max(0, -nz) elseif cz < c.size.zr then back = 0.35 + 1.3 * max(0, nz) end
  end
  c.front, c.back = (c.front or 0) + D * front, (c.back or 0) + D * back
  if index == 0 and speed > 19 / cfg.force ^ 0.5 and abs(nz) > 0.5 then c.cut = true end
  c.lampHurt = c.lampHurt or { [1] = 0, [-1] = 0 }
  local before = {}
  for _, part in ipairs(c.parts or {}) do before[part] = part.gone end
  if c.size then
    for s = 1, -1, -2 do
      local x, y, z = dent(d, s * 0.66 * c.size.W, 0.5 * c.size.H, c.size.F - 0.3)
      c.lampHurt[s] = c.lampHurt[s] + sqrt(x * x + y * y + z * z)
      if speed > 9 / cfg.force ^ 0.5 and nz < -0.5 and abs(cx - s * 0.66 * c.size.W) < 1.15 * c.size.W then c.lampHurt[s] = c.lampHurt[s] + 0.06 end
    end
    if cfg.parts then
      open(c)
      if c.bones and not c.bare then c.bare = true showBones(c, true) end
    end
  end
  loseParts(index, c, d, speed, shock)
  local gone = {}
  for _, part in ipairs(c.parts or {}) do if part.gone and not before[part] and part.sheets then gone[#gone + 1] = part end end
  if shock and shock.x and speed > 3.5 then
    throwShards(shock.x, shock.y, shock.z, shock.ground, shock.vx, shock.vy, shock.vz, shock.nx, shock.nz, speed)
  end
  c.hits = (c.hits or 0) + 1
  if not status:find('^Perdu') then status = string.format('Dernier choc : %.0f km/h, tôle enfoncée de %.0f cm.', speed * 3.6, D * 100) end
  say(string.format('car %d: hit %.1f m/s, crush %.2f m, %d parts off, %.1f ms', index, speed, D, #gone, (os.preciseClock() - from) * 1000))
  queue('car', function() bendCar(index, c, d, gone, speed) end, true)
end

----------------------------------------------------------------------------------------------------
-- Track

local walls = {}
local scars = 0
local PATCH_MAX = 52000
local track = nil

local SOFT = { 'guard', 'rail', 'fence', 'barrier', 'armco', 'metal', 'saku', 'tyre', 'tire', 'pylon', 'cone', 'grid', 'net' }
local HARD = { 'conc', 'wall', 'beton', 'stone', 'rock', 'brick', 'build', 'pillar', 'column', 'wal_' }
local function yielding(name)
  name = name:lower()
  for i = 1, #SOFT do if name:find(SOFT[i], 1, true) then return 1 end end
  for i = 1, #HARD do if name:find(HARD[i], 1, true) then return 0.45 end end
  return 0.7
end

local function segment(p, q, cx, cy, cz)
  local dx, dy, dz = q.x - p.x, q.y - p.y, q.z - p.z
  local l = dx * dx + dy * dy + dz * dz
  local t = l > 0 and max(0, min(1, ((cx - p.x) * dx + (cy - p.y) * dy + (cz - p.z) * dz) / l)) or 0
  local x, y, z = p.x + dx * t - cx, p.y + dy * t - cy, p.z + dz * t - cz
  return sqrt(x * x + y * y + z * z), sqrt(l)
end

-- Distance from a point to a triangle's plane, plus whether the point projects inside it
local function over(p, q, r, cx, cy, cz)
  local ax, ay, az = q.x - p.x, q.y - p.y, q.z - p.z
  local bx, by, bz = r.x - p.x, r.y - p.y, r.z - p.z
  local nx, ny, nz = ay * bz - az * by, az * bx - ax * bz, ax * by - ay * bx
  local nn = nx * nx + ny * ny + nz * nz
  if nn < 1e-12 then return nil end
  local wx, wy, wz = cx - p.x, cy - p.y, cz - p.z
  local g = ((ay * wz - az * wy) * nx + (az * wx - ax * wz) * ny + (ax * wy - ay * wx) * nz) / nn
  local b = ((wy * bz - wz * by) * nx + (wz * bx - wx * bz) * ny + (wx * by - wy * bx) * nz) / nn
  if g < 0 or b < 0 or g + b > 1 then return nil end
  return abs(wx * nx + wy * ny + wz * nz) / sqrt(nn), b, g
end

local function mix(out, a, b, k)
  local j = 1 - k
  out.pos.x, out.pos.y, out.pos.z = a.pos.x * j + b.pos.x * k, a.pos.y * j + b.pos.y * k, a.pos.z * j + b.pos.z * k
  out.normal.x, out.normal.y, out.normal.z = a.normal.x * j + b.normal.x * k, a.normal.y * j + b.normal.y * k, a.normal.z * j + b.normal.z * k
  out.uv.x, out.uv.y = a.uv.x * j + b.uv.x * k, a.uv.y * j + b.uv.y * k
end

local function patchVertex(patch, a, b, k)
  local n = patch.n
  if n >= PATCH_MAX then return nil end
  if n >= patch.room then
    local grown = ac.VertexBuffer(min(PATCH_MAX, patch.room * 2))
    copyVertices(grown.raw, patch.v.raw, n)
    patch.v, patch.room = grown, min(PATCH_MAX, patch.room * 2)
  end
  local raw = patch.v.raw
  raw[n] = raw[a]
  if b then mix(raw[n], raw[a], raw[b], k) end
  patch.n = n + 1
  return n
end

-- Cuts the triangles around the impact until they are small enough to bend. An edge is cut (or not)
-- on its own position only, so two neighbours always agree and no crack opens.
local function refine(patch, cx, cy, cz, reach, size)
  local tri, count = patch.tri, #patch.tri
  -- a face so large that all its edges are far away gets a point in its middle
  local more = {}
  for i = 1, count, 3 do
    local raw = patch.v.raw
    local a, b, c = tri[i], tri[i + 1], tri[i + 2]
    local pa, pb, pc = raw[a].pos, raw[b].pos, raw[c].pos
    local near = min((segment(pa, pb, cx, cy, cz)), (segment(pb, pc, cx, cy, cz)), (segment(pc, pa, cx, cy, cz)))
    local dist, kb, kc
    if near > reach then dist, kb, kc = over(pa, pb, pc, cx, cy, cz) end
    if dist and dist < reach then
      local e = patchVertex(patch, b, c, kc / max(1e-6, kb + kc))
      local o = e and patchVertex(patch, a, e, kb + kc)
      if o then
        tri[i], tri[i + 1], tri[i + 2] = a, b, o
        local k = #more
        more[k + 1], more[k + 2], more[k + 3], more[k + 4], more[k + 5], more[k + 6] = b, c, o, c, a, o
      end
    end
  end
  for i = 1, #more do tri[#tri + 1] = more[i] end

  for _ = 1, 16 do
    local mids, out, k, split = {}, {}, 0, false
    local function middle(a, b)
      if a > b then a, b = b, a end
      local key = a * 65536 + b
      local hit = mids[key]
      if hit ~= nil then return hit end
      local raw = patch.v.raw
      local dist, len = segment(raw[a].pos, raw[b].pos, cx, cy, cz)
      hit = false
      -- the allowed size grows with the distance: fine at the impact, coarse at the rim
      if dist < reach and len > size * (1 + 2 * dist / reach) then hit = patchVertex(patch, a, b, 0.5) or false end
      mids[key] = hit
      return hit
    end
    local function add(a, b, c) out[k + 1], out[k + 2], out[k + 3] = a, b, c k = k + 3 end
    for i = 1, #tri, 3 do
      local a, b, c = tri[i], tri[i + 1], tri[i + 2]
      local ab, bc, ca = middle(a, b), middle(b, c), middle(c, a)
      if ab or bc or ca then split = true end
      if ab and bc and ca then add(a, ab, ca) add(ab, b, bc) add(ca, bc, c) add(ab, bc, ca)
      elseif ab and bc then add(ab, b, bc) add(a, ab, bc) add(a, bc, c)
      elseif bc and ca then add(bc, c, ca) add(b, bc, ca) add(b, ca, a)
      elseif ca and ab then add(ca, a, ab) add(c, ca, ab) add(c, ab, b)
      elseif ab then add(a, ab, c) add(ab, b, c)
      elseif bc then add(b, bc, a) add(bc, c, a)
      elseif ca then add(c, ca, b) add(ca, a, b)
      else add(a, b, c) end
      if i % 768 == 1 then breathe() end
    end
    tri = out
    if not split then break end
  end
  patch.tri = tri
end

-- Meshes added to the track are never deleted. Deleting one kills the game, at once or a few seconds
-- later: hidden and left alone, they are harmless. The budget keeps the memory they hold small.
local spent, BUDGET = 0, 6e6                          -- vertices
local function twin(wall, name, verts, indices)
  local ref = wall.ref
  local made = ref:getParent():createMesh(name, ref:materialName(), verts, indices, false, false)
  if not made or #made == 0 then return nil end
  made:setMaterialsFrom(ref)
  if ref:isTransparent() then made:setTransparent(true) end
  spent = spent + verts:size()
  return made
end

local function retire(mesh)
  if mesh then mesh:setVisible(false) end
end

local function repairWall(wall)
  retire(wall.patchMesh)
  retire(wall.restMesh)
  if wall.hidden then wall.ref:setVisible(true) end
  if wall.original then wall.ref:alterVertices(wall.original) end
end

local function repairTrack()
  for _, wall in ipairs(walls) do repairWall(wall) end
  walls, scars = {}, 0
end

-- hx,hy,hz: point of the visible wall, out: wall normal (towards the road), base: ground height
local function keep(wall, stamp)
  wall.stamp = stamp
  if wall.new then wall.new = nil walls[#walls + 1] = wall end
  scars = scars + 1
end

local function dentWall(ref, hx, hy, hz, ox, oz, speed, base, stamp, room)
  local name = ref:name() .. ' ' .. ref:materialName()
  local soft = yielding(name)
  local D = min(0.75 * soft, 0.024 * speed * soft * cfg.force, room or 1)
  if D < 0.02 then return end
  local wall
  for _, w in ipairs(walls) do if same(w.ref, ref) then wall = w break end end
  if wall and wall.stamp == stamp then return end
  if not wall then
    local verts, indices = ref:getVertices(), ref:getIndices()
    if not verts or not indices or indices:size() < 3 then say('no geometry for ' .. name) return end
    wall = { ref = ref:clone(), name = name, v = verts, count = verts:size(), alive = indices, total = indices:size(), new = true }
    breathe()
  end

  -- the same spot can't be pushed back forever
  wall.marks = wall.marks or {}
  local deep = 0
  for _, k in ipairs(wall.marks) do
    if (k.x - hx) ^ 2 + (k.z - hz) ^ 2 < 1.7 then deep, room = deep + k.D, room or k.room end
  end
  D = min(D, min(0.8 * soft, room or 1) - deep)
  if D < 0.015 then return end
  wall.marks[#wall.marks + 1] = { x = hx, z = hz, D = D, room = room }

  -- into the mesh's own space
  local world = wall.ref:getParent():getWorldTransformationRaw()
  local inv = world and world:inverse()
  local c = inv and inv:transformPoint(vec3(hx, hy, hz)) or vec3(hx, hy, hz)
  local n = inv and inv:transformVector(vec3(-ox, 0, -oz)) or vec3(-ox, 0, -oz)
  local drop = hy - base
  local reach = 0.95 + 0.035 * min(speed, 40)
  local d = {
    cx = c.x, cy = c.y, cz = c.z, nx = n.x, ny = n.y, nz = n.z, tx = n.z, tz = -n.x,
    s0 = -0.06, D = D, L = 1.6, r0 = 0.22, r1 = reach, base = c.y - drop, rise = 0.4,
    wrinkle = soft < 0.6 and 0.02 or 0.012,
  }
  phases(d)

  local raw, idx, near, kept = wall.v.raw, wall.alive.raw, {}, 0
  local verified, coarse = wall.patch ~= nil, false
  for i = 0, wall.total - 1, 3 do
    local a, b, e = idx[i], idx[i + 1], idx[i + 2]
    if a >= wall.count or b >= wall.count or e >= wall.count then say('strange indices in ' .. name) return end
    local pa, pb, pe = raw[a].pos, raw[b].pos, raw[e].pos
    local x0, x1 = min(pa.x, pb.x, pe.x), max(pa.x, pb.x, pe.x)
    local z0, z1 = min(pa.z, pb.z, pe.z), max(pa.z, pb.z, pe.z)
    if x0 < c.x + reach and x1 > c.x - reach and z0 < c.z + reach and z1 > c.z - reach then
      local d1, l1 = segment(pa, pb, c.x, c.y, c.z)
      local d2, l2 = segment(pb, pe, c.x, c.y, c.z)
      local d3, l3 = segment(pe, pa, c.x, c.y, c.z)
      local close = min(d1, d2, d3)
      local plane = over(pa, pb, pe, c.x, c.y, c.z)
      if plane then close = min(close, plane) end
      if close < 0.06 then verified = true end
      if close < reach then
        near[#near + 1] = i
        if max(l1, l2, l3) > 0.45 then coarse = true end
      end
    end
    if i % 6144 == 0 then breathe() end
  end
  -- the ray says there is a wall here: if the vertices disagree, they are not usable
  if not verified then say('geometry of ' .. name .. ' does not match what is drawn, skipped') return end
  if #near == 0 and not wall.patch then return end

  if not coarse and not wall.patch then              -- detailed enough: bend it in place
    wall.original = wall.original or wall.ref:getVertices()
    local first, moved = wall.original.raw, 0
    for from = 0, wall.count - 1, STEP do
      moved = moved + bendRange(d, raw, first, nil, from, min(wall.count, from + STEP) - 1, 1)
      breathe()
    end
    wall.ref:alterVertices(wall.v)
    keep(wall, stamp)
    say(string.format('wall %s: bent in place, %d vertices, %.2f m', name, moved, D))
    return
  end

  if wall.original then copyVertices(wall.original.raw, wall.v.raw, wall.count) end
  local patch = wall.patch or { v = ac.VertexBuffer(4096), room = 4096, n = 0, tri = {} }
  if #near > 0 then
    local map, taken = {}, {}
    local function bring(i)
      local at = map[i]
      if not at then
        at = patch.n
        if at >= patch.room then patchVertex(patch, 0) patch.n = at end
        patch.v.raw[at] = raw[i]
        patch.n = at + 1
        map[i] = at
      end
      return at
    end
    if patch.n + #near * 3 > PATCH_MAX then say('patch full for ' .. name) return end
    for j = 1, #near do
      local i = near[j]
      taken[i] = true
      local k = #patch.tri
      patch.tri[k + 1], patch.tri[k + 2], patch.tri[k + 3] = bring(idx[i]), bring(idx[i + 1]), bring(idx[i + 2])
      if j % 512 == 0 then breathe() end
    end
    local rest = ac.IndicesBuffer(max(3, wall.total - #near * 3))
    for i = 0, wall.total - 1, 3 do
      if not taken[i] then
        rest.raw[kept], rest.raw[kept + 1], rest.raw[kept + 2] = idx[i], idx[i + 1], idx[i + 2]
        kept = kept + 3
      end
    end
    if kept == 0 then rest.raw[0], rest.raw[1], rest.raw[2] = 0, 0, 0 end
    wall.alive, wall.total = rest, kept
    breathe()
  end
  refine(patch, c.x, c.y, c.z, reach, 0.11)
  local moved = 0
  for from = 0, patch.n - 1, STEP do
    moved = moved + bendRange(d, patch.v.raw, nil, nil, from, min(patch.n, from + STEP) - 1)
    breathe()
  end

  local pv, pi = ac.VertexBuffer(patch.n), ac.IndicesBuffer(#patch.tri)
  copyVertices(pv.raw, patch.v.raw, patch.n)
  for i = 1, #patch.tri do pi.raw[i - 1] = patch.tri[i] end
  breathe()
  local newRest = (#near > 0 and wall.total > 0) and twin(wall, 'KAZE_REST', wall.v, wall.alive) or nil
  local newPatch = twin(wall, 'KAZE_DENT', pv, pi)
  if not newPatch or (#near > 0 and wall.total > 0 and not newRest) then
    retire(newPatch)
    retire(newRest)
    say('could not build ' .. name .. ', walls stay straight from now on')
    repairTrack()
    scars = 60
    return
  end
  retire(wall.patchMesh)
  if #near > 0 then retire(wall.restMesh) end
  wall.patch, wall.patchMesh = patch, newPatch
  if #near > 0 then wall.restMesh = newRest end
  wall.ref:setVisible(false)
  wall.hidden = true
  keep(wall, stamp)
  say(string.format('wall %s: %d faces cut, %d vertices bent, %.2f m', name, #near / 1, moved, D))
end

-- px,py,pz: contact (world), ox,oz: wall normal towards the road
function hitTrack(px, py, pz, ox, oz, speed)
  if scars >= 60 or spent > BUDGET then return end
  begin('track')
  say('looking for the wall')
  track = track or ac.findNodes('trackRoot:yes')
  local base = py - 0.6
  local down = physics.raycastTrack(vec3(px + ox * 0.8, py + 1, pz + oz * 0.8), vec3(0, -1, 0), 4)
  if down >= 0 then base = py + 1 - down end
  local seen, found, stamp = {}, 0, {}
  for _, spot in ipairs({ { 0, 0.55 }, { 0, 0.3 }, { 0, 0.85 }, { 0.4, 0.6 }, { -0.4, 0.6 }, { 0, 1.2 } }) do
    local x, y, z = px - oz * spot[1], base + spot[2], pz + ox * spot[1]
    local at, uv = vec3(), vec2()
    local ref = ac.emptySceneReference()
    local normal = vec3()
    local from = vec3(x + ox * 1.1, y, z + oz * 1.1)
    local dist = track:raycast(render.createRay(from, vec3(-ox, 0, -oz), 2.4), ref, at, normal, uv, 0)
    if dist >= 0 and dist <= 2.4 and #ref > 0 then
      local name = ref:name()
      if not name:find('^KAZE_') and not name:find('^veg_') and not seen[name] and abs(normal.y) < 0.92 then
        seen[name] = true
        found = found + 1
        -- a rail in front of a concrete wall can only bend as far as the wall
        local x1, z1, behind = from.x - ox * (dist + 0.04), from.z - oz * (dist + 0.04), ac.emptySceneReference()
        local room = track:raycast(render.createRay(vec3(x1, y, z1), vec3(-ox, 0, -oz), 0.8), behind, at, normal, uv, 0)
        if room < 0 or room > 0.8 or #behind == 0 or behind:name() == name then room = nil end
        dentWall(ref, from.x - ox * dist, y, from.z - oz * dist, ox, oz, speed, base, stamp, room)
      elseif name:find('^KAZE_') and not seen[name] then
        seen[name] = true
        found = found + 1
        for _, w in ipairs(walls) do
          if w.patchMesh and same(w.patchMesh, ref) or w.restMesh and same(w.restMesh, ref) then
            dentWall(w.ref, from.x - ox * dist, y, from.z - oz * dist, ox, oz, speed, base, stamp)
            break
          end
        end
      end
    end
    coroutine.yield()
  end
  if found == 0 then say('no visible wall at the contact') end
end

----------------------------------------------------------------------------------------------------
-- The compiler only gets the loops that do nothing but arithmetic on vertices. Everything that talks to the game
-- stays interpreted: slower, but it runs once.
if jit and jit.off then
  for _, f in ipairs({ refine, dentWall, hitTrack, fly, flyAll, launch, dropLoose, split, buffer, tear, prepare, panels, apart, loseWheel, loseParts,
    placed, thrown, refit, repairCar, pose, hang, leave, swingAll, report, feel, feelNothing, physTest, bendWheels, ref_copy,
    outline, habits, addBones, showBones, dropBones, diagnose, layout, pedals, runMechanics, runLamps, findLamps, loadCar,
    extract, second, build, owners, presplit, open, prewheel, makeShards, throwShards, openKit, isBlack, hull, paintOf, paintSpot, addBone,
    place, relining, folds, bendMesh, bendCar, crushCar, shape, outermost }) do pcall(jit.off, f, true) end
end

-- Impact detection: the speed a car loses during a contact is what bends it. The damage has to show in the very
-- frame the wall is hit, so it does not wait for the contact to be over: as soon as most of the closing speed is
-- gone, the shock is known.

for i = 0, sim.carsCount - 1 do
  cars[i] = { v = nil, calm = 0 }
end

-- Which way the wall faces (world, horizontal), asked from the physics
local function facing(t, contact, cx, cz, vx, vz, dvx, dvz, least)
  local origin = t:transformPoint(vec3(cx * 0.2, 0.7, cz * 0.55))
  local best, nx, nz = 1e9, nil, nil
  local point, normal = vec3(), vec3()
  local dirs = { vec3(contact.x - origin.x, 0, contact.z - origin.z), vec3(-dvx, 0, -dvz), vec3(vx, 0, vz) }
  for i = 1, 3 do
    local dir = dirs[i]
    if dir:length() > 0.05 then
      dir:normalize()
      local dist = physics.raycastTrack(origin, dir, 5, point, normal)
      if dist >= 0 and abs(normal.y) < 0.8 then
        local l = sqrt(normal.x * normal.x + normal.z * normal.z)
        local ax, az = normal.x / l, normal.z / l
        if ax * dir.x + az * dir.z > 0 then ax, az = -ax, -az end
        local gap = abs((contact.x - point.x) * ax + (contact.z - point.z) * az)
        if gap < 1.6 and gap < best and ax * dvx + az * dvz > least and ax * vx + az * vz < -0.8 then best, nx, nz = gap, ax, az end
      end
    end
  end
  return nx, nz
end

-- Everything that has to exist before a shock. Runs quietly over a few seconds.
function ready(index)
  local c = cars[index]
  loadCar(index)
  if c.state ~= 'ready' then return end
  if c.size and not c.engine then outside(function() layout(c, index) return true end) end
  if cfg.parts and c.parts and #c.parts > 0 then
    prepare(c)
    presplit(c)
    for _, wheel in ipairs(c.wheels) do prewheel(c, wheel) end
    addBones(c)
  end
  for _, mesh in ipairs(c.meshes) do if mesh.solid and mesh.lod == 1 and not mesh.px and not mesh.fine and not mesh.bone then probe(mesh) breathe() end end
  c.whole = true
  say(string.format('car %d: ready', index))
  if c.waiting then
    local a = c.waiting
    c.waiting = nil
    crushCar(index, a[1], a[2], a[3], a[4], a[5], a[6], a[7], a[8])
  end
end

local function busy(name)
  for i = 1, #jobs do if jobs[i].name == name then return true end end
  return false
end

local function strike(index, car, e, cx, cy, cz, nx, ny, nz, speed, wall)
  local t = car.bodyTransform
  local contact = t:transformPoint(vec3(cx, cy, cz))
  local n = car.worldToLocal:transformVector(vec3(nx, ny, nz))
  local nl = n:length()
  if nl < 1e-4 then return end
  n = n / nl
  if cfg.car then
    local c = cars[index]
    local down = physics.raycastTrack(vec3(contact.x + nx * 0.4, contact.y + 0.6, contact.z + nz * 0.4), vec3(0, -1, 0), 4)
    -- how the car, and what falls off it, moves once the wall has done its work
    local shock = { x = contact.x, y = contact.y, z = contact.z, ground = down >= 0 and contact.y + 0.6 - down or contact.y - cy,
      vx = e.vx + nx * speed * 1.02, vy = max(0, car.velocity.y), vz = e.vz + nz * speed * 1.02, nx = nx, nz = nz }
    if c.whole then
      local ok, err = pcall(crushCar, index, cx, cy, cz, n.x, n.y, n.z, speed, e.with == 0, shock)
      if not ok then say('shock failed: ' .. tostring(err)) end
    elseif not c.waiting then
      c.waiting = { cx, cy, cz, n.x, n.y, n.z, speed, e.with == 0 }
      if not c.asked then c.asked = true queue('loading', function() ready(index) end) end
    end
  end
  if cfg.track and wall and speed > 3 then
    local px, py, pz, ox, oz = contact.x, contact.y, contact.z, nx, nz
    queue('track', function() hitTrack(px, py, pz, ox, oz, speed) end)
  end
end

-- During the contact, every frame until it is recognized
local function early(index, car, c, e)
  local v = car.velocity
  local dvx, dvy, dvz = v.x - e.vx, v.y - e.vy, v.z - e.vz
  local total = sqrt(dvx * dvx + dvy * dvy + dvz * dvz)
  if total < MIN_HIT + TYRES * e.time then return end
  local cx, cy, cz = e.x / e.count, e.y / e.count, e.z / e.count
  if cy < 0.3 and abs(dvy) > sqrt(dvx * dvx + dvz * dvz) then return end
  if e.with == 0 then
    local t = car.bodyTransform
    local nx, nz = facing(t, t:transformPoint(vec3(cx, cy, cz)), cx, cz, e.vx, e.vz, dvx, dvz, 0.5)
    if not nx then return end
    local closing, lost = -(nx * e.vx + nz * e.vz), dvx * nx + dvz * nz
    if closing < 2.5 or lost < 0.4 * closing or lost < MIN_HIT then return end
    e.done = max(lost, min(closing * 0.92, lost * 1.5))
    strike(index, car, e, cx, cy, cz, nx, 0, nz, e.done, true)
  else
    if total > 1.12 * (e.last or 0) and e.time < 0.045 then e.last = total return end
    e.done = total
    strike(index, car, e, cx, cy, cz, dvx / total, dvy / total, dvz / total, total, false)
  end
end

local function finish(index, car, c)
  local e = c.hit
  c.hit = nil
  c.calm = 0.12
  if e.count == 0 then return end
  local dvx, dvy, dvz = car.velocity.x - e.vx, car.velocity.y - e.vy, car.velocity.z - e.vz
  local total = sqrt(dvx * dvx + dvy * dvy + dvz * dvz)
  local cx, cy, cz = e.x / e.count, e.y / e.count, e.z / e.count
  -- scraping the road while braking is a contact too, but no shock
  local shock = total - TYRES * e.time
  local flat = sqrt(dvx * dvx + dvz * dvz)
  if shock < MIN_HIT or cy < 0.3 and abs(dvy) > flat then
    if e.done then return end
    c.ignored = (c.ignored or 0) + 1
    if c.ignored <= 15 then
      say(string.format('contact ignored: %.1f m/s in %.2f s, at %.2f %.2f %.2f', total, e.time, cx, cy, cz))
    end
    return
  end
  local t = car.bodyTransform
  local nx, ny, nz = dvx / total, dvy / total, dvz / total
  local wall = false
  if e.with == 0 then
    local ax, az = facing(t, t:transformPoint(vec3(cx, cy, cz)), cx, cz, e.vx, e.vz, dvx, dvz, MIN_HIT)
    if ax then nx, ny, nz, wall = ax, 0, az, true end
  end
  local speed = abs(dvx * nx + dvy * ny + dvz * nz)
  if speed < MIN_HIT then return end
  if e.with == 0 and not wall and shock < 5 then return end   -- nothing solid in front: a bump in the road
  if e.done then                                     -- already shown: only what came on top of it is added
    if speed - e.done > max(3, 0.4 * e.done) then strike(index, car, e, cx, cy, cz, nx, ny, nz, speed - e.done, false) end
    return
  end
  strike(index, car, e, cx, cy, cz, nx, ny, nz, speed, wall)
end

local function watch(index, dt)
  local car, c = ac.getCar(index), cars[index]
  if not car or not c or not car.isActive then return end
  local v = car.velocity
  if not c.vx then c.vx, c.vy, c.vz = v.x, v.y, v.z return end
  c.calm = c.calm - dt
  local touching = car.collisionDepth > 0
  if touching and not c.hit and c.calm <= 0 then
    c.hit = { vx = c.vx, vy = c.vy, vz = c.vz, time = 0, x = 0, y = 0, z = 0, count = 0, with = car.collidedWith }
  end
  local e = c.hit
  if e then
    e.time = e.time + dt
    if touching and e.time < 0.08 then
      local p = car.collisionPosition
      e.x, e.y, e.z, e.count = e.x + p.x, e.y + p.y, e.z + p.z, e.count + 1
    end
    if not e.done and e.count > 0 then early(index, car, c, e) end
    if e.time > 0.09 then finish(index, car, c) end
  end
  c.vx, c.vy, c.vz = v.x, v.y, v.z
end

----------------------------------------------------------------------------------------------------
-- While the self-test runs, the driver is told to stay put, and in a solo race the car holds its own
-- brakes. The dashboard shows it; when it is hidden, a plain message is drawn from here.

local function tell()
  ac.store('kaze.test', string.format('%d|%.3f|%d|%d', test.on and 1 or test.after > 0 and 2 or test.ask and 3 or 0,
    test.share, math.ceil(max(0, test.total - test.age)), test.held and 1 or 0))
end

local function testing(on)
  if on then
    test.on, test.age, test.share, test.goal, test.after, test.ask = true, 0, 0, 0.3, 0, nil
  elseif test.on then
    test.on, test.after, test.share = false, 3.5, 1
    save('TEST_TIME', floor(test.age * 10) / 10)
    say(string.format('self-test: done in %.1f s', test.age))
  end
end

local function testsDue()
  return ini:get('CRASH', 'TESTED', 0) ~= TESTS or cfg.phys and allowed() and ini:get('CRASH', 'PHYS_TESTED', 0) ~= TESTS
end

-- The car has to stand still: nothing starts while it is moving
local function standstill()
  local car, asked = ac.getCar(0), 0
  while car.speedKmh > 3 do
    asked = asked + sim.dt
    test.ask = asked < 25 or nil
    coroutine.yield()
  end
  test.ask = nil
end

local function watchTest(dt)
  if test.on then
    test.age = test.age + dt
    test.share = test.share + (test.goal - test.share) * min(1, dt * 0.7)
    if not test.probe and allowed() then
      test.held = true
      pedals(1, 0)
    end
  elseif test.held then
    test.held = nil
    pedals(0, 1)
  end
  if test.after > 0 then test.after = test.after - dt end
  if test.on or test.after > 0 or test.ask or test.told then
    tell()
    test.told = test.on or test.after > 0 or test.ask
  end
end

local BLACK, PALE, GOOD, WARN = rgbm(0, 0, 0, 0.62), rgbm(0.96, 0.97, 0.98, 1), rgbm(0.35, 0.92, 0.55, 1), rgbm(1, 0.68, 0.16, 1)
local function drawTest()
  if not (test.on or test.after > 0 or test.ask) then return end
  if os.time() - (tonumber(ac.load('kaze.hud')) or 0) < 3 then return end
  local size = ac.getUI().windowSize
  local w, x, y = 520, size.x / 2 - 260, size.y * 0.16
  ui.transparentWindow('kazeTest', vec2(x, y), vec2(w, 96), true, function()
    ui.drawRectFilled(vec2(0, 0), vec2(w, 96), BLACK, 10)
    ui.pushFont(ui.Font.Title)
    ui.setCursor(vec2(22, 12))
    ui.textColored(test.on and 'TEST DES DÉGÂTS EN COURS' or test.ask and 'ARRÊTE-TOI POUR LE TEST DES DÉGÂTS' or "C'EST BON, ROULE !",
      test.on and PALE or test.ask and WARN or GOOD)
    ui.popFont()
    if test.on then
      ui.setCursor(vec2(22, 46))
      ui.textColored(string.format('%s Encore %d s.', test.held and 'Voiture bloquée.' or 'Reste à l\'arrêt.', math.ceil(max(1, test.total - test.age))), WARN)
      ui.drawRectFilled(vec2(22, 74), vec2(w - 22, 80), rgbm(1, 1, 1, 0.2), 3)
      ui.drawRectFilled(vec2(22, 74), vec2(22 + (w - 44) * test.share, 80), PALE, 3)
    end
  end)
end

-- First start of a version: every engine call a crash needs is made once, on a car that has just
-- appeared. If one of them can't work here, better to learn it now than at 200 km/h.
local function selfTest()
  if cfg.car and cars[0].whole then
    local c0 = cars[0]
    local function wait(n) for _ = 1, n do coroutine.yield() end end
    local function settle() repeat coroutine.yield() until not busy('car') end
    say('self-test: small front crash')
    trace = true
    crushCar(0, 0, 0.45, 2.2, 0, 0, -1, 4, true)
    settle()
    trace = false
    test.goal = 0.6
    if cfg.parts and c0.split then
      say('self-test: parts')
      begin('parts')
      for _, part in ipairs(c0.parts) do
        if part.node and not part.gone then
          if (part.slot == 1 or part.slot == 6) and not part.hang then hang(c0, part, 0)
          elseif part.slot == 4 then leave(0, c0, part, 6) end
        end
      end
      loseWheel(0, c0, c0.wheels[1], 5, true)
      local p = ac.getCar(0).position
      throwShards(p.x, p.y + 0.6, p.z, p.y, 0, 0, 0, 1, 0, 6)
      wait(40)
      for _, part in ipairs(c0.parts) do if part.slot == 1 and part.node then leave(0, c0, part, 4) end end
      wait(20)
      say('self-test: a big one')
      crushCar(0, 0.5, 0.45, 2.1, -0.3, 0, -0.95, 16, true)
      settle()
      wait(30)
      say('self-test: parts ok')
      begin('car')
    end
    wait(20)
    dropLoose()
    repairCar(0)
    wait(20)
    status = 'Roule, je surveille.'
    say('self-test: car ok')
  end
  test.goal = 0.8
  if cfg.track then
    begin('track')
    say('self-test: track')
    track = track or ac.findNodes('trackRoot:yes')
    local p, ref, at, normal, uv = ac.getCar(0).position, ac.emptySceneReference(), vec3(), vec3(), vec2()
    local readable = 0
    for i = 0, 7 do
      local a = i * 0.785
      local ray = render.createRay(vec3(p.x, p.y + 0.6, p.z), vec3(sin(a), i % 2 == 0 and -0.05 or 0, sin(a + 1.571)), 40)
      local dist = track:raycast(ray, ref, at, normal, uv, 0)
      if dist >= 0 and #ref > 0 then
        local v, k = ref:getVertices(), ref:getIndices()
        say(string.format('self-test: %s at %.1f m, %d vertices', ref:name(), dist, v and v:size() or 0))
        if v and k and readable == 0 then
          readable = 1
          local made = ref:getParent():createMesh('KAZE_TEST', ref:materialName(), v, k, false, false)
          if made and #made > 0 then
            made:setMaterialsFrom(ref)
            for _ = 1, 10 do coroutine.yield() end
            made:setVisible(false)
          end
        end
      end
      coroutine.yield()
    end
    for _ = 1, 30 do coroutine.yield() end
    say('self-test: track ok')
  end
  clearNote()
  save('TESTED', TESTS)
end

local function runTests(again)
  local all = again or ini:get('CRASH', 'TESTED', 0) ~= TESTS
  local body = all and cfg.car and cars[0].whole
  local feet = (again or ini:get('CRASH', 'PHYS_TESTED', 0) ~= TESTS) and cfg.phys and allowed()
  if not (body or all and cfg.track or feet) then testing(false) return end
  if not test.on then standstill() testing(true) end
  local ok, err = pcall(function()
    if all then selfTest() end
    if feet then physTest(cars[0]) end
  end)
  test.probe = nil
  testing(false)
  if not ok then error(err) end
end

local function repairAll(why)
  if test and test.on then test.on, test.probe, test.after = false, nil, 0 end
  local kept = {}                                    -- a car being prepared goes on being prepared
  for i = 1, #jobs do if jobs[i].name == 'loading' then kept[#kept + 1] = jobs[i] end end
  jobs = kept
  for i in pairs(cars) do
    cars[i].hit, cars[i].vx, cars[i].calm, cars[i].waiting = nil, nil, 0.5, nil
    if cars[i].whole then repairCar(i, why == 'button') end
  end
  dropLoose()
  for i = 1, #shards do if shards[i].live ~= nil then shards[i].live = nil hide(shards[i].node) end end
  repairTrack()
  status = 'Tout est réparé.'
  if cfg.light then pcall(runLamps, 0) end
  if why then say('repaired: ' .. why) end
end

ac.onSessionStart(function() repairAll('new session') end)
ac.onCarJumped(-1, function(index)
  local c = cars[index]
  if not c then return end
  c.hit, c.vx, c.calm = nil, nil, 0.5
  if index == 0 and (c.hits or 0) > 0 then repairAll('car reset') elseif c.whole and (c.hits or 0) > 0 then repairCar(index) end
end)
ac.onRelease(function()
  -- what was added is removed by the game itself: here, the model's own meshes just get their shape back
  pcall(dropLoose)
  for i, c in pairs(cars) do if c.whole and (c.hits or 0) > 0 then pcall(repairCar, i) end end
  pcall(repairTrack)
  pcall(runLamps, 0)
  clearNote()
end)

local age, replay, failed, scan = 0, sim.isReplayActive, 0, 1
function crashUpdate(dt)
  if failed > 3 then return end
  local ok, err = pcall(function()
    if sim.isPaused or dt <= 0 then runJobs() return end
    if sim.isReplayActive ~= replay then
      replay = sim.isReplayActive
      repairAll('replay switch')
    end
    dt = min(dt, 0.1)
    age = age + dt
    still = ac.getCar(0).speedKmh < 3
    if cfg.car and not cars[0].asked and age > (testsDue() and 0.5 or 2) then
      cars[0].asked = true
      queue('loading', function()
        if testsDue() then standstill() testing(true) end        -- told from the start, before the driver leaves
        begin('parts')
        ready(0)
        pcall(report, cars[0])
        say('physics open to apps: ' .. tostring(allowed()))
        findLamps(cars[0])
        cars[0].tests = true
      end)
    end
    if cars[0].tests and #jobs == 0 then
      cars[0].tests = nil
      queue('test', function() runTests(false) end)
    end
    -- in traffic, the closest cars get ready too, so that they break as fast
    scan = scan - dt
    if scan <= 0 then
      scan = 1
      if cfg.car and #jobs == 0 and cars[0].whole and sim.carsCount > 1 and loaded < MAX_CARS then
        local best, near, me = nil, 70, ac.getCar(0).position
        for i = 1, sim.carsCount - 1 do
          local car = ac.getCar(i)
          if car and car.isActive and not cars[i].asked then
            local p = car.position
            local far = sqrt((p.x - me.x) ^ 2 + (p.z - me.z) ^ 2)
            if far < near then best, near = i, far end
          end
        end
        if best then
          cars[best].asked = true
          queue('loading', function() ready(best) end)
        end
      end
    end
    for i = 0, sim.carsCount - 1 do watch(i, dt) end
    if #loose > 0 then flyAll(min(dt, 0.04)) end
    flyShards(min(dt, 0.04))
    swingAll(min(dt, 0.04))
    if cars[0].size and not cars[0].engine then layout(cars[0]) end     -- not from a job: there, the game answers nothing
    runMechanics(dt)
    watchTest(dt)
    if cfg.light then runLamps(dt) end
    runJobs()
    if noted and #jobs == 0 then
      noteAge = noteAge + dt
      if noteAge > 2 then clearNote() end
    end
  end)
  if not ok then
    failed = failed + 1
    say('error: ' .. tostring(err))
  end
end

----------------------------------------------------------------------------------------------------
-- Film bars: in replays (2.39:1) and in outside cameras (2:1), never from the driver's seat

cfg.bars = ini:get('CRASH', 'BARS', 0) ~= 0
local barSize = 0
local function drawBars(dt)
  local want = 0
  local size = ac.getUI().windowSize
  if cfg.bars and size.y > 0 then
    if sim.isReplayActive then want = (size.y - size.x / 2.39) / 2
    elseif sim.cameraMode ~= ac.CameraMode.Cockpit then want = (size.y - size.x / 2) / 2 end
  end
  barSize = barSize + (max(0, want) - barSize) * min(1, (dt or 0.016) * 5)
  if barSize < 1 then return end
  ui.transparentWindow('kazeBars', vec2(0, 0), size, true, function()
    ui.drawRectFilled(vec2(0, 0), vec2(size.x, barSize), rgbm(0, 0, 0, 1))
    ui.drawRectFilled(vec2(0, size.y - barSize), size, rgbm(0, 0, 0, 1))
  end)
end

local barsFailed = false
function crashBars(dt)
  if barsFailed then return end
  local ok, err = pcall(function() drawBars(dt) drawTest() end)
  if not ok then barsFailed = true say('bars: ' .. tostring(err)) end
end

----------------------------------------------------------------------------------------------------
-- Small in-game window

function crashWindow()
  ui.textWrapped(failed > 3 and 'Arrêté après plusieurs erreurs (voir le log CSP).' or status)
  ui.offsetCursorY(6)
  local value, moved = ui.slider('##force', cfg.force * 100, 30, 200, 'Force : %.0f %%')
  if moved then cfg.force = value / 100 save('FORCE', cfg.force) end
  if ui.checkbox('Voitures', cfg.car) then cfg.car = not cfg.car save('CAR', cfg.car and 1 or 0) save('BLOCKED_CAR', 0) end
  if ui.checkbox('Pièces arrachées', cfg.parts) then
    cfg.parts = not cfg.parts
    save('PARTS', cfg.parts and 1 or 0) save('BLOCKED_PARTS', 0)
    if cfg.parts and cars[0].whole and not cars[0].split then
      repairAll('parts switched on')
      cars[0].whole = nil
      queue('loading', function() ready(0) end)
    end
  end
  if ui.checkbox('Bandes cinéma (replay et caméras extérieures)', cfg.bars) then cfg.bars = not cfg.bars save('BARS', cfg.bars and 1 or 0) end
  if ui.checkbox('Dégâts sur la conduite (solo)', cfg.phys) then cfg.phys = not cfg.phys save('PHYS', cfg.phys and 1 or 0) save('BLOCKED_PHYS', 0) if not cfg.phys and cars[0] then feelNothing(cars[0], true) end end
  if ui.checkbox('Barrières et murs', cfg.track) then cfg.track = not cfg.track save('TRACK', cfg.track and 1 or 0) save('BLOCKED_TRACK', 0) end
  ui.offsetCursorY(6)
  if ui.button('Tout réparer', vec2(-0.1, 0)) then repairAll('button') end
  if not test.on and ui.button('Refaire le test des dégâts', vec2(-0.1, 0)) then
    repairAll('new test')
    queue('test', function() runTests(true) end)
  end
end

say('ready')
