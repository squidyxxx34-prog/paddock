-- Kaze HUD: revs, speed, pedals, lap, tyres and what is left of the car.
-- Everything is drawn with lines, digits and letters included: no font, no picture, no shader.

local VERSION = 3
local floor, max, min, abs, sin = math.floor, math.max, math.min, math.abs, math.sin
local ini = ac.INIConfig.load(__dirname .. '/settings.ini')
local sim = ac.getSim()
local NOTE = __dirname .. '/pending.txt'
local function say(text) ac.log('KazeHUD: ' .. text) end
local function get(key, default) return ini:get('HUD', key, default) end
local function save(key, value) ini:setAndSave('HUD', key, value) end

local HOME = { speed = { 0.835, 0.86 }, car = { 0.085, 0.83 }, lap = { 0.5, 0.065 } }
local ORDER = { 'speed', 'car', 'lap' }
local TITLES = { speed = 'Compteur', car = 'Dégâts et pneus', lap = 'Chrono' }
local SIZES = { speed = { 500, 210 }, car = { 190, 270 }, lap = { 470, 74 } }
local cfg = { on = get('ON', 1) ~= 0, size = max(0.5, min(1.8, get('SIZE', 1))) }
local blocks = {}
for _, id in ipairs(ORDER) do
  local K = id:upper()
  blocks[id] = { on = get(K, 1) ~= 0, x = get(K .. '_X', HOME[id][1]), y = get(K .. '_Y', HOME[id][2]) }
end

-- If the game died during this app's first seconds, it does not try again until asked to
local blocked = get('BLOCKED', 0) == VERSION
if io.fileExists(NOTE) then
  blocked = true
  save('BLOCKED', VERSION)
  pcall(io.deleteFile, NOTE)
  say('the game died while the HUD was starting, it is now off')
end

----------------------------------------------------------------------------------------------------
-- Lettering: strokes on a 4 x 6 grid, corners rounded once at load

local GLYPHS = {
  ['0'] = 'z0,0 4,0 4,6 0,6', ['1'] = '0.7,1.3 2.4,0 2.4,6', ['2'] = '0,0 4,0 4,3 0,3 0,6 4,6',
  ['3'] = '0,0 4,0 4,6 0,6|1,3 4,3', ['4'] = '0,0 0,3.7 4,3.7|3.2,1.8 3.2,6', ['5'] = '4,0 0,0 0,2.7 4,2.7 4,6 0,6',
  ['6'] = '4,0 0,0 0,6 4,6 4,2.7 0,2.7', ['7'] = '0,0 4,0 1.5,6', ['8'] = 'z0,0 4,0 4,6 0,6|0,3 4,3',
  ['9'] = '4,3.3 0,3.3 0,0 4,0 4,6 0,6',
  A = '0,6 0,0 4,0 4,6|0,3.6 4,3.6', B = 'z0,0 3.4,0 3.4,2.9 4,2.9 4,6 0,6|0,2.9 3.4,2.9', C = '4,0 0,0 0,6 4,6',
  D = 'z0,0 3,0 4,1.4 4,4.6 3,6 0,6', E = '4,0 0,0 0,6 4,6|0,3 3.2,3', F = '4,0 0,0 0,6|0,3 3.2,3',
  G = '4,0 0,0 0,6 4,6 4,3.2 2.2,3.2', H = '0,0 0,6|4,0 4,6|0,3 4,3', I = '2,0 2,6', J = '4,0 4,6 0,6 0,4.4',
  K = '0,0 0,6|4,0 0,3.2|1.2,2.4 4,6', L = '0,0 0,6 4,6', M = '0,6 0,0 2,3 4,0 4,6', N = '0,6 0,0 4,6 4,0',
  O = 'z0,0 4,0 4,6 0,6', P = '0,6 0,0 4,0 4,3.4 0,3.4', Q = 'z0,0 4,0 4,6 0,6|2.6,4.4 4.4,6.6', R = '0,6 0,0 4,0 4,3.2 0,3.2|2,3.2 4,6',
  S = '4,0 0,0 0,3 4,3 4,6 0,6', T = '0,0 4,0|2,0 2,6', U = '0,0 0,6 4,6 4,0', V = '0,0 2,6 4,0', W = '0,0 0.9,6 2,2.6 3.1,6 4,0',
  X = '0,0 4,6|4,0 0,6', Y = '0,0 2,3 4,0|2,3 2,6', Z = '0,0 4,0 0,6 4,6',
  ['-'] = '0.6,3 3.4,3', ['+'] = '0.4,3 3.6,3|2,1.4 2,4.6', ['/'] = '0.4,6 3.6,0', [':'] = '0.9,1.3 0.9,2.2|0.9,3.9 0.9,4.8', ['.'] = '0.5,5.1 0.5,6',
  ["'"] = '0.8,0 0.5,1.7', ['!'] = '0.9,0 0.9,3.9|0.9,5.3 0.9,6', [','] = '0.8,5.2 0.2,7',
}
local NARROW = { [':'] = 2, ['.'] = 1.4, I = 4, ['1'] = 4, ["'"] = 1.2, ['!'] = 1.8, [','] = 1.2 }

local function round(points, closed)
  local out, n, R = {}, #points, 0.75
  for i = 1, n do
    local p, a, b = points[i], points[(i - 2) % n + 1], points[i % n + 1]
    if not closed and (i == 1 or i == n) then
      out[#out + 1] = p
    else
      local ax, ay, bx, by = a[1] - p[1], a[2] - p[2], b[1] - p[1], b[2] - p[2]
      local la, lb = math.sqrt(ax * ax + ay * ay), math.sqrt(bx * bx + by * by)
      local r = min(R, la / 2, lb / 2)
      local x0, y0, x1, y1 = p[1] + ax / la * r, p[2] + ay / la * r, p[1] + bx / lb * r, p[2] + by / lb * r
      for k = 0, 4 do
        local t = k / 4
        local u = 1 - t
        out[#out + 1] = { u * u * x0 + 2 * u * t * p[1] + t * t * x1, u * u * y0 + 2 * u * t * p[2] + t * t * y1 }
      end
    end
  end
  return out
end

local font = {}
for ch, text in pairs(GLYPHS) do
  local strokes = {}
  for part in text:gmatch('[^|]+') do
    local closed, points = part:sub(1, 1) == 'z', {}
    for x, y in part:gmatch('([%d%.]+),([%d%.]+)') do points[#points + 1] = { tonumber(x), tonumber(y) } end
    strokes[#strokes + 1] = { closed = closed, points = round(points, closed) }
  end
  font[ch] = { w = NARROW[ch] or 4, strokes = strokes }
end

local P, A, B, C, D = vec2(), vec2(), vec2(), vec2(), vec2()
local SLANT = 0.13

local function width(text, h, gap)
  local u, w = h / 6, 0
  for i = 1, #text do
    local g = font[text:sub(i, i)]
    w = w + ((g and g.w or 2.4) + (gap or 1.7)) * u
  end
  return w - (gap or 1.7) * u
end

local SHADE = rgbm(0, 0, 0, 0.42)
local function write(text, x, y, h, weight, color, align, gap)
  local u = h / 6
  if align then x = x - width(text, h, gap) * align end
  for pass = 1, 2 do
    local at = x
    local thick = pass == 1 and weight + max(2, h * 0.05) or weight
    for i = 1, #text do
      local g = font[text:sub(i, i)]
      if g then
        for _, s in ipairs(g.strokes) do
          ui.pathClear()
          for k = 1, #s.points do
            local p = s.points[k]
            ui.pathLineTo(P:set(at + (p[1] + (6 - p[2]) * SLANT) * u, y + p[2] * u))
          end
          ui.pathStroke(pass == 1 and SHADE or color, s.closed, thick)
        end
      end
      at = at + ((g and g.w or 2.4) + (gap or 1.7)) * u
    end
  end
end

----------------------------------------------------------------------------------------------------
-- Colours

local WHITE, DIM, GHOST = rgbm(0.96, 0.97, 0.98, 1), rgbm(0.96, 0.97, 0.98, 0.72), rgbm(1, 1, 1, 0.2)
local RED, AMBER, GREEN, BLUE = rgbm(1, 0.2, 0.16, 1), rgbm(1, 0.68, 0.16, 1), rgbm(0.35, 0.92, 0.55, 1), rgbm(0.4, 0.72, 1, 1)
local EDGE = rgbm(0, 0, 0, 0.35)
local CLEAR, VEIL = rgbm(0, 0, 0, 0), rgbm(0, 0, 0, 0.55)
local mixed = rgbm()

local function blend(a, b, t)
  t = max(0, min(1, t))
  mixed.r, mixed.g, mixed.b = a.r + (b.r - a.r) * t, a.g + (b.g - a.g) * t, a.b + (b.b - a.b) * t
  mixed.mult = a.mult + (b.mult - a.mult) * t
  return mixed
end

local function quad(x0, y0, x1, y1, x2, y2, x3, y3, color)
  ui.drawQuadFilled(A:set(x0, y0), B:set(x1, y1), C:set(x2, y2), D:set(x3, y3), color)
end
-- upright bar leaning like the lettering; y is its foot
local function blade(x, y, w, h, color)
  local l = h * SLANT
  quad(x + l, y - h, x + w + l, y - h, x + w, y, x, y, color)
end
local function bar(x, y, w, h, value, color)
  local l = h * SLANT
  quad(x + l - 1, y - 1, x + w + l + 1, y - 1, x + w + 1, y + h + 1, x - 1, y + h + 1, EDGE)
  quad(x + l, y, x + w + l, y, x + w, y + h, x, y + h, GHOST)
  if value > 0.005 then
    local f = w * min(1, value)
    quad(x + l, y, x + f + l, y, x + f, y + h, x, y + h, color)
  end
end

----------------------------------------------------------------------------------------------------
-- 1. Revs, speed, gear, pedals

local top, clock = 0, 0
local smooth = { rpm = 0, gas = 0, brake = 0 }
local BLADES = 46

local function drawSpeed(car, x, y, s)
  top = max(top, car.rpmLimiter > 1000 and car.rpmLimiter or 0, car.rpm)
  local limit = max(4000, top)
  local share = smooth.rpm / limit
  local hot = share > 0.955
  local blink = hot and sin(clock * 55) > 0
  -- the ribbon: blades growing with the revs, like a gust
  local step = 460 / BLADES
  for i = 1, BLADES do
    local t = i / BLADES
    local h = (8 + 40 * t * t) * s
    local bx, by = x + (8 + (i - 1) * step) * s, y + (64 - 10 * t) * s
    local w = (step - 3.4) * s
    blade(bx - 1, by + 1, w + 2, h + 2, EDGE)
    local lit = max(0, min(1, share * BLADES - i + 1))
    if lit > 0 then
      blade(bx, by, w, h, blink and RED or t > 0.93 and RED or t > 0.84 and AMBER or WHITE)
      if lit < 1 then blade(bx, by, w, h * 0.999, EDGE) end
    else
      blade(bx, by, w, h, t > 0.93 and rgbm(1, 0.2, 0.16, 0.35) or GHOST)
    end
  end
  -- gear and speed
  local gear = car.gear < 0 and 'R' or car.gear == 0 and 'N' or tostring(car.gear)
  write(gear, x + 462 * s, y + 86 * s, 92 * s, 9.5 * s, blink and RED or WHITE, 1)
  write(tostring(floor(abs(car.speedKmh) + 0.5)), x + 352 * s, y + 86 * s, 66 * s, 5.4 * s, WHITE, 1)
  write('KM/H', x + 352 * s, y + 164 * s, 13 * s, 1.8 * s, DIM, 1)
  -- pedals
  bar(x + 12 * s, y + 92 * s, 128 * s, 9 * s, smooth.gas, car.tractionControlInAction and AMBER or WHITE)
  bar(x + 10 * s, y + 109 * s, 128 * s, 9 * s, smooth.brake, car.absInAction and AMBER or RED)
  local note, color = nil, DIM
  if car.handbrake > 0.1 then note, color = 'FREIN A MAIN', RED
  elseif car.absInAction then note, color = 'ABS', AMBER
  elseif car.tractionControlInAction then note, color = 'TC', AMBER
  elseif car.turboBoost > 0.05 then note = string.format('%.1f BAR', car.turboBoost) end
  if note then write(note, x + 9 * s, y + 130 * s, 13 * s, 1.8 * s, color) end
  local low = car.maxFuel > 0 and car.fuel < car.maxFuel * 0.1
  write(string.format('%d L', floor(car.fuel + 0.5)), x + 6 * s, y + 152 * s, 13 * s, 1.8 * s, low and AMBER or DIM)
end

----------------------------------------------------------------------------------------------------
-- 2. The car from above, piece by piece: white in place, amber bent, red hanging, empty once lost

local PIECES = {      -- slot, then the corners of each shape, on a car 100 wide and 200 long
  { 1, { 14, 8, 30, 1, 70, 1, 86, 8, 84, 17, 16, 17 } },
  { 11, { 14, 20, 27, 20, 27, 62, 13, 62 } }, { 12, { 73, 20, 86, 20, 87, 62, 73, 62 } },
  { 10, { 30, 20, 70, 20, 72, 60, 28, 60 } },
  { 6, { 13, 65, 24, 65, 24, 118, 13, 118 } }, { 7, { 76, 65, 87, 65, 87, 118, 76, 118 } },
  { 8, { 8, 67, 11, 67, 11, 128, 8, 128 } }, { 9, { 89, 67, 92, 67, 92, 128, 89, 128 } },
  { 4, { 1, 66, 10, 63, 10, 70, 3, 72 } }, { 5, { 99, 66, 90, 63, 90, 70, 97, 72 } },
  { 13, { 28, 142, 72, 142, 70, 168, 30, 168 } },
  { 2, { 14, 172, 86, 172, 84, 182, 70, 187, 30, 187, 16, 182 } },
  { 3, { 10, 191, 90, 191, 90, 198, 10, 198 } },
}
local SHELL = { { 28, 66, 72, 66, 74, 84, 26, 84 }, { 27, 87, 73, 87, 73, 122, 27, 122 }, { 27, 125, 73, 125, 71, 138, 29, 138 },
  { 13, 121, 24, 121, 25, 168, 14, 168 }, { 76, 121, 87, 121, 86, 168, 75, 168 } }
local WHEELS = { { -6, 26 }, { 96, 26 }, { -6, 132 }, { 96, 132 } }
local NAMES = { 'PARE-CHOCS AVANT', 'PARE-CHOCS ARRIERE', 'AILERON', 'RETRO GAUCHE', 'RETRO DROIT', 'PORTIERE GAUCHE', 'PORTIERE DROITE',
  'BAS DE CAISSE G', 'BAS DE CAISSE D', 'CAPOT', 'AILE AVANT GAUCHE', 'AILE AVANT DROITE', 'CAPOT MOTEUR', 'ROUE AV GAUCHE', 'ROUE AV DROITE', 'ROUE AR GAUCHE', 'ROUE AR DROITE' }
local WORDS = { [1] = 'TOUCHE', [2] = 'PEND', [3] = 'PERDU' }
local BODY = rgbm(0.96, 0.97, 0.98, 0.5)

local states, news, newsAge = {}, nil, 99
local broken, water, stuck, stuckAge = {}, 0, false, 0
for i = 1, 17 do states[i] = 0 end
local function readDamage()
  local text = ac.load('kaze.damage')
  if type(text) ~= 'string' or #text < 17 then return end
  local best = 0
  for i = 1, 17 do
    local n = tonumber(text:sub(i, i)) or 0
    if n > states[i] and n >= best and n > 1 then
      best = n
      news = { NAMES[i], n == 3 and i >= 14 and 'PERDUE' or WORDS[n], n == 3 and RED or AMBER }
      newsAge = 0
    end
    states[i] = n
  end
  local t, s, words = text:match('|(%d+)|(%d)|(.*)$')
  water = tonumber(t) or 0
  if (s == '1') ~= stuck then stuck, stuckAge = s == '1', 0 end
  broken = {}
  for word in (words or ''):gmatch('[^;]+') do broken[#broken + 1] = word end
end

local function shape(points, x, y, k, color, filled)
  ui.pathClear()
  for i = 1, #points, 2 do ui.pathLineTo(P:set(x + points[i] * k, y + points[i + 1] * k)) end
  if filled then ui.pathFillConvex(color) else ui.pathStroke(color, true, 1.2) end
end

local function drawCar(car, x, y, s)
  local k = 1.12 * s
  local ox, oy = x + 39 * s, y + 6 * s
  for _, p in ipairs(SHELL) do shape(p, ox, oy, k, EDGE, true) shape(p, ox, oy, k, GHOST, true) end
  for _, piece in ipairs(PIECES) do
    local st, points = states[piece[1]], piece[2]
    if st == 3 then
      shape(points, ox, oy, k, RED, false)
    else
      shape(points, ox, oy, k, EDGE, true)
      shape(points, ox, oy, k, st == 2 and (sin(clock * 9) > -0.3 and RED or GHOST) or st == 1 and AMBER or BODY, true)
    end
  end
  for i = 1, 4 do
    local wheel, st, at = car.wheels[i - 1], states[13 + i], WHEELS[i]
    local wx, wy = ox + at[1] * k, oy + at[2] * k
    local best, temp = wheel.tyreOptimumTemperature, wheel.tyreCoreTemperature
    local color = WHITE
    if best > 20 then
      local off = temp - best
      color = off < 0 and blend(WHITE, BLUE, (-off - 12) / 35) or blend(WHITE, RED, (off - 10) / 30)
    end
    if wheel.isBlown then color = RED end
    local lean = st == 1 and 3 * k or 0
    if st == 3 then
      quad(wx, wy, wx + 10 * k, wy, wx + 10 * k, wy + 34 * k, wx, wy + 34 * k, rgbm(1, 0.2, 0.16, 0.22))
      write('X', wx + 5 * k, wy + 12 * k, 9 * k, 1.8 * s, RED, 0.5)
    else
      quad(wx + lean - 1, wy - 1, wx + 10 * k + lean + 1, wy - 1, wx + 10 * k - lean + 1, wy + 34 * k + 1, wx - lean - 1, wy + 34 * k + 1, EDGE)
      quad(wx + lean, wy, wx + 10 * k + lean, wy, wx + 10 * k - lean, wy + 34 * k, wx - lean, wy + 34 * k, st == 1 and AMBER or color)
      if temp > 1 and best > 20 then
        write(tostring(floor(temp + 0.5)), wx + (i % 2 == 1 and -5 or 15) * k, wy + 12 * k, 11 * s, 1.6 * s, DIM, i % 2 == 1 and 1 or 0)
      end
    end
  end
  -- what no longer works, and how hot the engine is
  local line = y + 14 * s
  for _, word in ipairs(broken) do
    write(word, x + 196 * s, line, 12 * s, 1.8 * s, (word:find('ABIME') or word:find('FAUSSEE') or word:find('PHARE ')) and AMBER or RED)
    line = line + 22 * s
  end
  if water > 0 then
    write('EAU ' .. floor(water) .. ' C', x + 194 * s, line + 2 * s, 12 * s, 1.8 * s, water > 112 and RED or water > 100 and AMBER or DIM)
    bar(x + 192 * s, line + 21 * s, 90 * s, 6 * s, (water - 80) / 50, water > 112 and RED or AMBER)
  end
  if news and newsAge < 6 then
    write(news[1], x + 4 * s, y - 38 * s, 12 * s, 1.7 * s, WHITE)
    write(news[2], x + 2 * s, y - 19 * s, 12 * s, 2 * s, news[3])
  end
end

----------------------------------------------------------------------------------------------------
-- 3. Lap

local function clockText(ms)
  if ms <= 0 then return '-:--.---' end
  return string.format('%d:%02d.%03d', floor(ms / 60000), floor(ms / 1000) % 60, floor(ms) % 1000)
end
local function drawLap(car, x, y, s)
  write(clockText(max(1, car.lapTimeMs)), x + 235 * s, y + 6 * s, 30 * s, 2.9 * s, car.isLapValid == false and AMBER or WHITE, 0.5)
  local best, last = car.bestLapTimeMs, car.previousLapTimeMs
  if best > 0 then
    local d = car.performanceMeter
    if abs(d) < 99 then write(string.format('%+.2f', d), x + 235 * s, y + 50 * s, 13 * s, 1.8 * s, d > 0 and RED or GREEN, 0.5) end
    write('RECORD', x + 460 * s, y + 6 * s, 11 * s, 1.5 * s, DIM, 1)
    write(clockText(best), x + 460 * s, y + 24 * s, 15 * s, 1.9 * s, WHITE, 1)
  end
  if last > 0 then
    write('DERNIER', x + 10 * s, y + 6 * s, 11 * s, 1.5 * s, DIM)
    write(clockText(last), x + 8 * s, y + 24 * s, 15 * s, 1.9 * s, WHITE)
  end
end

----------------------------------------------------------------------------------------------------

-- 4. The car can't go on
local function drawStuck(size, s)
  if not stuck or stuckAge > 9 then return end
  local x, y = size.x / 2, size.y * 0.7
  ui.drawRectFilledMultiColor(A:set(x - 420 * s, y - 22 * s), B:set(x, y + 78 * s), CLEAR, VEIL, VEIL, CLEAR)
  ui.drawRectFilledMultiColor(A:set(x, y - 22 * s), B:set(x + 420 * s, y + 78 * s), VEIL, CLEAR, CLEAR, VEIL)
  write('VOITURE HS', x, y - 4 * s, 34 * s, 3.4 * s, RED, 0.5, 2.1)
  write('RETOUR AUX STANDS POUR REPARER', x, y + 46 * s, 13 * s, 1.8 * s, WHITE, 0.5)
end

-- 5. Kaze Crash trying itself out: a dozen seconds during which the car must not move
local trial, trialAge = { state = 0, share = 0, left = 0, held = false }, 0
local function readTrial()
  local text = ac.load('kaze.test')
  if type(text) ~= 'string' then return end
  local state, share, left, held = text:match('^(%d)|([%d%.]+)|(%d+)|(%d)')
  state = tonumber(state) or 0
  if state ~= trial.state then trialAge = 0 end
  trial.state, trial.share, trial.left, trial.held = state, tonumber(share) or 0, tonumber(left) or 0, held == '1'
end

local shownShare = 0
local function drawTrial(size, s, dt)
  if trial.state == 0 then shownShare = 0 return end
  trialAge = trialAge + dt
  shownShare = shownShare + (trial.share - shownShare) * min(1, dt * 6)
  local x, y = size.x / 2, size.y * 0.2
  local tall = trial.state == 1 and 112 or 72
  ui.drawRectFilledMultiColor(A:set(x - 470 * s, y - 26 * s), B:set(x, y + tall * s), CLEAR, VEIL, VEIL, CLEAR)
  ui.drawRectFilledMultiColor(A:set(x, y - 26 * s), B:set(x + 470 * s, y + tall * s), VEIL, CLEAR, CLEAR, VEIL)
  if trial.state == 1 then
    write('TEST DES DEGATS EN COURS', x, y - 6 * s, 26 * s, 2.7 * s, WHITE, 0.5, 2)
    write(trial.held and "VOITURE BLOQUEE, NE PARS PAS" or "RESTE A L'ARRET", x, y + 36 * s, 14 * s, 1.9 * s, sin(trialAge * 5) > -0.4 and AMBER or DIM, 0.5)
    bar(x - 210 * s, y + 66 * s, 420 * s, 9 * s, shownShare, WHITE)
    write(string.format('ENCORE %d SEC', max(1, trial.left)), x, y + 86 * s, 12 * s, 1.7 * s, DIM, 0.5)
  elseif trial.state == 2 then
    write("C'EST BON, ROULE !", x, y, 30 * s, 3 * s, GREEN, 0.5, 2)
  else
    write("ARRETE-TOI", x, y - 8 * s, 28 * s, 3 * s, AMBER, 0.5, 2)
    write('LE TEST DES DEGATS DOIT PASSER', x, y + 36 * s, 13 * s, 1.8 * s, WHITE, 0.5)
  end
end

local DRAW = { speed = drawSpeed, car = drawCar, lap = drawLap }
local moving, held, hx, hy = false, nil, 0, 0
local poll, shown = 0, 0

local function area(id, size, s)
  local b, S = blocks[id], SIZES[id]
  local w, h = S[1] * s, S[2] * s
  local x = max(0, min(size.x - w, b.x * size.x - w / 2))
  local y = max(0, min(size.y - h, b.y * size.y - h / 2))
  return x, y, w, h
end

local function move(size, s)
  local m = ui.mousePos()
  if not ui.mouseDown() then
    if held then save(held:upper() .. '_X', blocks[held].x) save(held:upper() .. '_Y', blocks[held].y) end
    held = nil
  elseif not held then
    for _, id in ipairs(ORDER) do
      local x, y, w, h = area(id, size, s)
      if blocks[id].on and m.x > x and m.x < x + w and m.y > y and m.y < y + h then
        held, hx, hy = id, m.x - (x + w / 2), m.y - (y + h / 2)
        break
      end
    end
  end
  if held then blocks[held].x, blocks[held].y = (m.x - hx) / size.x, (m.y - hy) / size.y end
end

local function draw(dt)
  local size = ac.getUI().windowSize
  if size.y < 100 or sim.isReplayActive or sim.isInMainMenu and not moving then return end
  local car = ac.getCar(0)
  if not car then return end
  clock, newsAge, stuckAge = clock + dt, newsAge + dt, stuckAge + dt
  smooth.rpm = smooth.rpm + (car.rpm - smooth.rpm) * min(1, dt * 28)
  smooth.gas = smooth.gas + (car.gas - smooth.gas) * min(1, dt * 25)
  smooth.brake = smooth.brake + (car.brake - smooth.brake) * min(1, dt * 25)
  poll = poll - dt
  if poll <= 0 then
    poll = 0.2
    readDamage()
    readTrial()
    ac.store('kaze.hud', os.time())       -- Kaze Crash shows its own message when this one is not there
  end
  local s = size.y / 1080 * cfg.size
  if moving then move(size, s) end
  ui.transparentWindow('kazeHud', vec2(0, 0), size, true, function()
    for _, id in ipairs(ORDER) do
      if blocks[id].on then
        local x, y, w, h = area(id, size, s)
        if moving then
          ui.drawRectFilled(A:set(x, y), B:set(x + w, y + h), held == id and rgbm(1, 1, 1, 0.16) or rgbm(1, 1, 1, 0.08), 6 * s)
        end
        if id ~= 'lap' or moving or car.lapTimeMs > 0 then DRAW[id](car, x, y, s) end
      end
    end
    drawStuck(size, s)
    drawTrial(size, s, dt)
  end)
end

local failed = false
function hudDraw(dt)
  if failed or blocked or not cfg.on then return end
  if shown == 0 then pcall(io.save, NOTE, 'hud') end
  if shown < 5 then
    shown = shown + max(0.001, dt or 0.016)
    if shown >= 5 then pcall(io.deleteFile, NOTE) say('running') end
  end
  local ok, err = pcall(draw, min(0.1, max(0.0001, dt or 0.016)))
  if not ok then failed = true pcall(io.deleteFile, NOTE) say('error: ' .. tostring(err)) end
end

function hudWindow()
  if blocked then
    ui.textWrapped("Le jeu a planté pendant le démarrage du HUD, il s'est donc coupé.")
    if ui.button('Réessayer', vec2(-0.1, 0)) then blocked = false shown = 0 save('BLOCKED', 0) end
    return
  end
  if failed then ui.textWrapped('Arrêté après une erreur (voir le log CSP).') return end
  if ui.checkbox('Afficher le HUD', cfg.on) then cfg.on = not cfg.on save('ON', cfg.on and 1 or 0) end
  for _, id in ipairs(ORDER) do
    local b = blocks[id]
    if ui.checkbox(TITLES[id], b.on) then b.on = not b.on save(id:upper(), b.on and 1 or 0) end
  end
  local value, changed = ui.slider('##size', cfg.size * 100, 50, 180, 'Taille : %.0f %%')
  if changed then cfg.size = value / 100 save('SIZE', cfg.size) end
  if ui.checkbox('Déplacer les blocs à la souris', moving) then moving = not moving held = nil end
  if ui.button("Remettre à la place d'origine", vec2(-0.1, 0)) then
    for _, id in ipairs(ORDER) do
      blocks[id].x, blocks[id].y = HOME[id][1], HOME[id][2]
      save(id:upper() .. '_X', HOME[id][1]) save(id:upper() .. '_Y', HOME[id][2])
    end
  end
end

ac.onRelease(function() pcall(io.deleteFile, NOTE) end)
say('ready')
