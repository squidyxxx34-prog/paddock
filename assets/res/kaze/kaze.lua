--[[
  Kaze 2: a photographic look for Assetto Corsa, layered on the weather style it is installed over.

  The scene is lit in linear colour space, then goes through Kaze's own film pipeline before the game's
  post-processing: ambient occlusion, exposure, local exposure, bloom and a film curve.
  Everything here is loaded last, so it only has to nudge values the style reads every frame.
]]

local VERSION = '2.1'
local cfg = ac.INIConfig.scriptSettings()
local FOG = math.saturate(cfg:get('KAZE', 'FOG', 0.5))            -- share kept of the fog in the chosen weather
local HAZE = math.saturate(cfg:get('KAZE', 'HAZE', 0.25))         -- share kept of the haze in clear weather
local SUN = math.clamp(cfg:get('KAZE', 'SUN', 1), 0.5, 1.5)
local COLOR = math.clamp(cfg:get('KAZE', 'COLOR', 1), 0, 2)
local CINEMA = cfg:get('KAZE', 'CINEMA', 0) ~= 0                 -- film look: darker, warmer, lens effects
local QUALITY = math.clamp(cfg:get('KAZE', 'QUALITY', 2), 0, 3)  -- 0: no ambient occlusion, 2: everything, 3: occlusion at full resolution
local FILM = cfg:get('KAZE', 'FILM', 1) ~= 0 and Sim.isPostProcessingActive ~= false

--------------------------------------------------------------------------------------------------------
-- Film pipeline
--------------------------------------------------------------------------------------------------------
local serial = 0
local function pass(textures, values, code)
  serial = serial + 1   -- passes with the same key would share their values
  return { textures = textures, values = values, directValuesExchange = true, cacheKey = serial, shader = code }
end

-- With an upscaler (DLSS, FSR 2...) the depth is smaller than the picture: everything about it is counted in its own pixels.
local DEPTH = [[
float2 Grid() {
  uint w, h;
  txDepth.GetDimensions(w, h);
  return float2(w, h);
}
int2 Cell(float2 px) { return int2(px * Grid() / gSize); }
float LinZ(int2 c) { return gNF.x * gNF.y / (gNF.y - txDepth.Load(int3(c, 0)) * (gNF.y - gNF.x)); }
]]

-- Ambient occlusion: how much of the sky each point is hidden from by what surrounds it. Half resolution (STEP 2)
-- and 12 samples on three turns of a spiral, or every pixel (STEP 1) and 20 samples on five turns.
local STEP, COUNT = QUALITY > 2.5 and 1 or 2, QUALITY > 2.5 and 20 or 12
local GRID = ('#define STEP %d\n#define COUNT %d\n'):format(STEP, COUNT)
local AO = GRID .. DEPTH .. [[
float3 At(int2 c, float2 size) {
  c = clamp(c, int2(0, 0), int2(size) - int2(1, 1));
  float z = LinZ(c);
  float2 u = (float2(c) + 0.5) / size * 2 - 1;
  return float3(u.x * gTan.x * z, -u.y * gTan.y * z, z);
}
float4 main(PS_IN pin) {
  int2 h = int2(pin.PosH.xy);
  float2 size = Grid();
  int2 c = Cell(float2(h * STEP) + 0.5);
  float3 p = At(c, size);
  float R = min(0.8 + p.z * 0.03, 8);
  float r = min(R / (p.z * gTan.y * 2), 0.2) * size.y;
  float ao = 1;
  if (p.z < 600 && r > 3) {
    float3 a = At(c + int2(1, 0), size) - p;
    float3 b = p - At(c - int2(1, 0), size);
    float3 t = At(c + int2(0, 1), size) - p;
    float3 o = p - At(c - int2(0, 1), size);
    float3 dx = abs(a.z) < abs(b.z) ? a : b;
    float3 dy = abs(t.z) < abs(o.z) ? t : o;
    float3 n = normalize(cross(dx, dy));
    uint2 m = uint2(h) & 3;
    uint e = m.x ^ m.y;
    float phi = float(((e & 1) << 3) | ((m.y & 1) << 2) | (e & 2) | ((m.y & 2) >> 1)) * 0.3926991;
    float skip = 0.035 + p.z * 0.0035;
    float s = 0;
    for (int i = 0; i < COUNT; ++i) {
      float al = (i + 0.5) / COUNT;
      float an = al * (COUNT * 1.5707963) + phi;
      float2 d = float2(cos(an), sin(an)) * (al * r);
      float3 v = At(c + int2(floor(d + 0.5)), size) - p;
      float vv = dot(v, v);
      float f = max(0, 1 - vv / (R * R));
      s += f * f * f * max(0, dot(v, n) - skip) / (vv / R + 0.01 * R);
    }
    ao = saturate(1 - s * (5.0 / COUNT));
  }
  return float4(ao, p.z, 0, 1);
}]]

-- The occlusion pattern repeats every 4 pixels: averaging exactly 4 by 4 leaves no grain at all.
local AOBLUR = [[
float4 main(PS_IN pin) {
  int2 c = int2(pin.PosH.xy);
  float z = txAO.Load(int3(c, 0)).y;
  float s = 0;
  float w = 0;
  for (int i = 0; i < 16; ++i) {
    int2 q = clamp(c + int2((i & 3) - 2, (i >> 2) - 2), int2(0, 0), int2(gSize) - int2(1, 1));
    float2 t = txAO.Load(int3(q, 0)).xy;
    float k = max(0, 1 - abs(t.y - z) / (z * 0.04 + 0.05));
    s += t.x * k;
    w += k;
  }
  return float4(s / max(w, 0.001), z, 0, 1);
}]]

-- Quarter resolution copy: 16 pixels each, sparks tamed so that they do not flicker in the bloom.
local DOWN = [[
float4 main(PS_IN pin) {
  float E = gExposure.x * exp2(-gExposure.y * clamp(txEye.Load(int3(0, 0, 0)).x, gExposure.z, gExposure.w));
  float3 s = 0;
  float w = 0;
  for (int i = 0; i < 4; ++i) {
    float2 o = float2((i & 1) * 2 - 1, (i >> 1) * 2 - 1) * gPx;
    float3 c = max(txHDR.SampleLevel(samLinearClamp, pin.Tex + o, 0).rgb, 0) * gScale;
    float l = dot(c, float3(0.2126, 0.7152, 0.0722));
    c *= min(1, gCap / (l * E + 1e-6));           // a lamp a thousand times brighter than the road is still just white
    float k = 1 / (1 + min(l * E, gCap));
    s += c * k;
    w += k;
  }
  return float4(s / w, 1);
}]]

local HALVE = [[
float4 main(PS_IN pin) {
  float3 s = 0;
  for (int i = 0; i < 4; ++i) s += txIn.SampleLevel(samLinearClamp, pin.Tex + float2((i & 1) * 2 - 1, (i >> 1) * 2 - 1) * gPx, 0).rgb;
  return float4(s * 0.25, 1);
}]]

local LOGLUM = [[
float4 main(PS_IN pin) {
  float s = 0;
  for (int i = 0; i < 4; ++i) {
    float3 c = txIn.SampleLevel(samLinearClamp, pin.Tex + float2((i & 1) * 2 - 1, (i >> 1) * 2 - 1) * gPx, 0).rgb;
    s += log2(max(dot(c, float3(0.2126, 0.7152, 0.0722)), 1e-5));
  }
  return float4(s * 0.25, 0, 0, 1);
}]]

-- The eye: average of the picture, mostly its middle, followed over time.
local EYE = [[
float4 main(PS_IN pin) {
  float s = 0;
  float w = 0;
  for (int i = 0; i < 48; ++i) {
    float2 u = (float2(i % 8, i / 8) + 0.5) / float2(8, 6);
    float2 d = (u - float2(0.5, 0.55)) / float2(0.41, 0.4);
    float k = exp(-dot(d, d));
    s += txLog.SampleLevel(samLinearClamp, u, 0).x * k;
    w += k;
  }
  float now = s / w;
  float was = txWas.Load(int3(0, 0, 0)).x + gShift;
  float rate = now > was ? gRate.x : gRate.y;
  return float4(lerp(was, now, rate), 0, 0, 1);
}]]

-- Anamorphic lens: bright lamps draw a thin horizontal line of light. First pass keeps only the lamps.
local LAMPS = [[
float4 main(PS_IN pin) {
  float3 a = (txIn.SampleLevel(samLinearClamp, pin.Tex - float2(gPx.x, 0), 0).rgb + txIn.SampleLevel(samLinearClamp, pin.Tex + float2(gPx.x, 0), 0).rgb) * 0.5;
  float E = gExposure.x * exp2(-gExposure.y * clamp(txEye.Load(int3(0, 0, 0)).x, gExposure.z, gExposure.w));
  return float4(a * saturate((dot(a, float3(0.2126, 0.7152, 0.0722)) * E - 2.5) / 5), 1);
}]]

local STREAK = [[
float4 main(PS_IN pin) {
  float3 s = 0;
  float w = 0;
  for (int i = -14; i <= 14; ++i) {
    float k = exp(-abs(float(i)) * 0.2);
    s += txIn.SampleLevel(samLinearClamp, pin.Tex + float2(i * gPx.x * 1.5, 0), 0).rgb * k;
    w += k;
  }
  return float4(s / w, 1);
}]]

local FINAL = GRID .. DEPTH .. [[
static const float3 LUM = float3(0.2126, 0.7152, 0.0722);
float3 Film(float3 c) {
  c = float3(dot(c, float3(0.842479062253094, 0.0784335999999992, 0.0792237451477643)),
             dot(c, float3(0.0423282422610123, 0.878468636469772, 0.0791661274605434)),
             dot(c, float3(0.0423756549057051, 0.0784336, 0.879142973793104)));
  c = saturate((log2(max(c, 1e-10)) + 12.47393) / 16.5);
  float3 d = c * c;
  float3 q = d * d;
  c = 15.5 * q * d - 40.14 * q * c + 31.96 * q - 6.868 * d * c + 0.4298 * d + 0.1191 * c - 0.00232;
  c = pow(max(c, 0), gFilm.x);
  float l = dot(c, LUM);
  float hue = max(c.r, max(c.g, c.b)) - min(c.r, min(c.g, c.b));
  c = l + (c - l) * (1 + (gFilm.y - 1) * saturate(hue * 9));   // greys stay grey: tarmac shows no coloured specks
  return saturate(float3(dot(c, float3(1.19687900512017, -0.0980208811401368, -0.0990297440797205)),
                         dot(c, float3(-0.0528968517574562, 1.15190312990417, -0.0989611768448433)),
                         dot(c, float3(-0.0529716355144438, -0.0980434501171241, 1.15107367264116))));
}
float Shade(float2 px, float z) {
#if STEP == 1
  return txAO.Load(int3(int2(px), 0)).x;
#else
  float2 g = px * 0.5;
  float2 b = floor(g);
  float2 f = g - b;
  float s = 0;
  float t = 0;
  for (int i = 0; i < 4; ++i) {
    float2 o = float2(i & 1, i >> 1);
    float2 a = txAO.Load(int3(int2(b + o), 0)).xy;
    float2 k = o * f + (1 - o) * (1 - f);
    float w = (k.x * k.y + 0.001) / (0.02 + abs(a.y - z) / z);
    s += a.x * w;
    t += w;
  }
  return s / t;
#endif
}
float4 main(PS_IN pin) {
  float3 x = min(max(txHDR.SampleLevel(samPointClamp, pin.Tex, 0).rgb, 0) * gScale, 6e4);
  float E = gExposure.x * exp2(-gExposure.y * clamp(txEye.Load(int3(0, 0, 0)).x, gExposure.z, gExposure.w));
  x *= E;
  float l = dot(x, LUM);
  if (gShade > 0) {
    float z = LinZ(Cell(pin.PosH.xy));
    float a = Shade(pin.PosH.xy, z);
    x *= 1 - (1 - a) * gShade * saturate(1 - z / 400) * (1 - saturate((l - 1.5) / 3));
  }
  float around = txLog.SampleLevel(samLinearClamp, pin.Tex, 0).x + log2(E);
  x *= exp2(clamp((-2.474 - around) * gLocal.x, -gLocal.y, gLocal.z));
  float3 halo = txB1.SampleLevel(samLinearClamp, pin.Tex, 0).rgb * 0.5 + txB2.SampleLevel(samLinearClamp, pin.Tex, 0).rgb * 0.3
    + txB3.SampleLevel(samLinearClamp, pin.Tex, 0).rgb * 0.2;
  x = lerp(x, halo * E, gHalo);
  if (gLine.x + gLine.z > 0) x += txLine.SampleLevel(samLinearClamp, pin.Tex, 0).rgb * E * gLine;
  x *= gTint;
  float m = dot(x, LUM);
  if (m > gKnee.x) x *= (gKnee.x + (m - gKnee.x) / (1 + (m - gKnee.x) / gKnee.y)) / m;
  float2 v = (pin.Tex - 0.5) * float2(1.15, 1);
  x *= 1 - gVignette * smoothstep(0.1, 0.75, dot(v, v) * 1.6);
  float3 c = Film(x);
  c = c + gDeep * (1 - c) * (1 - c) * (1 - c);
  float n = frac(52.9829189 * frac(dot(pin.PosH.xy, float2(0.06711056, 0.00583715)))) - 0.5;
  return float4(max(0, c + n / 255.0) * gOut, 1);
}]]

local films, broken = {}, false
local F16, R16, RG16, R32 = render.TextureFormat.R16G16B16A16.Float, render.TextureFormat.R16.Float, render.TextureFormat.R16G16.Float, render.TextureFormat.R32.Float
local function canvas(w, h, format) return ui.ExtraCanvas(vec2(math.max(1, math.ceil(w)), math.max(1, math.ceil(h))), 1, render.AntialiasingMode.None, format) end

local function build(size)
  local w, h = size.x, size.y
  local f = { size = size:clone() }
  f.ao, f.aoSoft = canvas(w / STEP, h / STEP, RG16), canvas(w / STEP, h / STEP, RG16)
  f.q1, f.b1 = canvas(w / 4, h / 4, F16), canvas(w / 4, h / 4, F16)
  f.q2, f.b2 = canvas(w / 16, h / 16, F16), canvas(w / 16, h / 16, F16)
  f.q3, f.b3 = canvas(w / 64, h / 64, F16), canvas(w / 64, h / 64, F16)
  f.lamps, f.line = canvas(w / 16, h / 4, F16), canvas(w / 16, h / 4, F16)
  f.log, f.logSoft = canvas(w / 16, h / 16, R16), canvas(w / 16, h / 16, R16)
  f.eyeA, f.eyeB = canvas(1, 1, R32), canvas(1, 1, R32)
  f.out = canvas(w, h, F16)
  local depth, hdr = 'dynamic::pp::depth', 'dynamic::pp::hdr'
  f.pAO = pass({ ['txDepth.1'] = depth }, { gSize = vec2(w, h), gTan = vec2(1, 1), gNF = vec2(0.1, 1e4) }, AO)
  f.pAOBlur = pass({ ['txAO.2'] = f.ao }, { gSize = f.ao:size() }, AOBLUR)
  f.pDown = pass({ txHDR = hdr, ['txEye.1'] = f.eyeA }, { gPx = vec2(1 / w, 1 / h), gScale = 1, gCap = 16, gExposure = vec4(0.2, 0.75, -8, 4) }, DOWN)
  f.pQ2 = pass({ txIn = f.q1 }, { gPx = vec2(1, 1):div(f.q1:size()) }, HALVE)
  f.pQ3 = pass({ txIn = f.q2 }, { gPx = vec2(1, 1):div(f.q2:size()) }, HALVE)
  f.pLog = pass({ txIn = f.q1 }, { gPx = vec2(1, 1):div(f.q1:size()) }, LOGLUM)
  f.pEye = pass({ ['txLog.1'] = f.logSoft, ['txWas.1'] = f.eyeA }, { gRate = vec2(1, 1), gShift = 0 }, EYE)
  f.pLamps = pass({ txIn = f.q1, ['txEye.1'] = f.eyeA }, { gPx = vec2(1, 1):div(f.q1:size()), gExposure = vec4(0.2, 0.75, -8, 4) }, LAMPS)
  f.pLine = pass({ txIn = f.lamps }, { gPx = vec2(1, 1):div(f.lamps:size()) }, STREAK)
  f.pFinal = pass({ txHDR = hdr, ['txDepth.1'] = depth, ['txAO.2'] = f.aoSoft, ['txLog.1'] = f.logSoft, ['txEye.1'] = f.eyeB,
      txB1 = f.b1, txB2 = f.b2, txB3 = f.b3, txLine = f.line },
    { gNF = vec2(0.1, 1e4), gSize = vec2(w, h), gScale = 1, gExposure = vec4(0.2, 0.75, -8, 4), gShade = 1, gLocal = vec3(0.35, 1.5, 1.3), gHalo = 0.05,
      gTint = vec3(1, 1, 1), gFilm = vec2(1.25, 1.35), gDeep = vec3(), gLine = vec3(), gVignette = 0, gOut = 1, gKnee = vec2(2, 8) }, FINAL)
  f.fresh = 3
  return f
end

KAZE = {
  exposure = 0.215, adapt = 0.75, night = 0.72, cockpit = 0.7,  -- brightness of the picture, by night, from the driver's seat
  cap = 14, knee = vec2(2, 8),                                   -- how lamps and reflections roll off to white
  shade = 1, localk = 0.35, localDown = 1.5, localUp = 1.3, halo = 0.05,
  nightLocal = 0.5, nightDown = 2.5,                             -- by night the eye copes with more: headlights keep the grain of the road
  punch = 1.25, sat = 1.35, satGolden = 1.32, satNight = 1.15,
  tint = vec3(1, 1, 1), deep = vec3(0, 0, 0), line = vec3(0, 0, 0), vignette = 0,
  ambient = 2.2, ambientSat = 0.75, ambientGolden = 0.45,       -- light in the shade: four times too weak in the style underneath
  sunGolden = 0.55, tintGolden = vec3(1.07, 1, 0.84),            -- low sun: gold over the whole picture, not orange tarmac and blue shade
  nightSky = rgb(0.42, 0.3, 0.26), nightClouds = 0.3,            -- a city sky at night: dark, not navy blue
}
if CINEMA then
  KAZE.punch, KAZE.sat, KAZE.vignette = 1.32, 1.3, 0.3
  KAZE.tint, KAZE.deep, KAZE.line = vec3(1.02, 1, 0.97), vec3(0, 0.008, 0.016), vec3(0.008, 0.013, 0.022)
end
local lastBrightness = -1
local vecOne = vec3(1, 1, 1)

-- Light: every change is made on the values the style hands to the game
local golden = 0
local work = rgb()
for _, name in ipairs({ 'setAmbientColor', 'setExtraAmbientColor' }) do
  local set = ac[name]
  ac[name] = function(color)
    if not UseGammaFix then return set(color) end
    set(work:set(color):adjustSaturation(math.lerp(KAZE.ambientSat, KAZE.ambientGolden, golden)):scale(KAZE.ambient))
  end
end
local setDistant = ac.setDistantAmbientColor
ac.setDistantAmbientColor = function(color, distance)
  if not UseGammaFix then return setDistant(color, distance) end
  setDistant(work:set(color):adjustSaturation(math.lerp(KAZE.ambientSat, KAZE.ambientGolden, golden)):scale(KAZE.ambient), distance)
end
for _, name in ipairs({ 'setLightColor', 'setSpecularColor' }) do
  local set = ac[name]
  ac[name] = function(color)
    if not UseGammaFix then return set(color) end
    set(work:set(color):adjustSaturation(math.lerp(1, KAZE.sunGolden, golden)):scale(SUN))
  end
end

-- Without the film pipeline (post-processing off, or refused by the graphics driver), Kaze falls back to
-- the regular colour space and to its first look, which only nudges the numbers of the style underneath.
local saturation, balance, deep = ac.ColorCorrectionSaturation(), ac.ColorCorrectionModulationRgb(), ac.ColorCorrectionBiasRgb()
ac.addWeatherColorCorrection(saturation)
ac.addWeatherColorCorrection(balance)
if CINEMA then ac.addWeatherColorCorrection(deep) end

local function classic()
  SunLightIntensity = (CINEMA and 0.92 or 0.78) * SUN
  AmbientLightIntensity = CINEMA and 8.5 or 9.6
  SunColor = CINEMA and rgb(1, 0.93, 0.83) or rgb(1, 0.965, 0.915)
  MoonLightMult = 0.85
  MoonColor = (CINEMA and rgb(0.65, 1.15, 1.75) or rgb(0.8, 1.2, 1.7)):scale(1.5)
  LightPollutionBrightness = 0.16
end
local initialize, raysIntensity = InitializeConsts, SunRaysIntensity
function InitializeConsts(linear)
  initialize(linear)
  SunRaysIntensity = raysIntensity * (CINEMA and 1.6 or 1)
  if not linear then classic() end
end
if not FILM then Overrides.gamma = false end
SunRaysIntensity = raysIntensity * (CINEMA and 1.6 or 1)
if not UseGammaFix then classic() end

local function gradeClassic()
  if UseGammaFix then saturation.value = 1 balance.color:set(1, 1, 1) deep.color:set(0, 0, 0) return end
  local low, day = math.lerpInvSat(SunDir.y, 0.35, 0.08) * math.lerpInvSat(SunDir.y, -0.12, 0) * CurrentConditions.clear, 1 - NightK
  if CINEMA then
    saturation.value = 1 + (0.04 * low - 0.05 - 0.04 * NightK) * COLOR
    balance.color:set(1 + (0.045 * day + 0.05 * low - 0.04 * NightK) * COLOR, 1 + 0.004 * day * COLOR, 1 + (0.05 * NightK - 0.065 * day - 0.05 * low) * COLOR)
    deep.color:set(-0.0015 * COLOR, 0.0012 * COLOR, 0.0035 * COLOR)
  else
    saturation.value = 1 + (0.05 * low - 0.03 - 0.03 * NightK) * COLOR
    balance.color:set(1 + (0.03 * low - 0.015 * NightK) * COLOR, 1, 1 + (0.025 * NightK - 0.04 * low) * COLOR)
  end
end

-- Fog: the style's thick fog leaves very little to see. Thinned here only for the fog itself.
local applyFog = ApplyFog
function ApplyFog(dt)
  local fog, city = FinalFog, CityHaze
  FinalFog, CityHaze = fog * FOG, city * (CINEMA and math.min(1, HAZE + 0.12) or HAZE)
  applyFog(dt)
  if not UseGammaFix then
    local clear = 1 - math.min(1, fog * 3)
    if clear > 0 then
      local seen = math.max(0, math.lerp(FinalFog, 1, CityHaze * 0.5))
      ac.setFogBlend(math.min(1, math.lerp(0.3, 1.1, seen ^ 0.5)) * math.lerp(1, HAZE, clear))
    end
  end
  FinalFog, CityHaze = fog, city
end

local nightSky = ac.SkyExtraGradient()
nightSky.isAdditive, nightSky.isIncludedInCalculate = false, false
nightSky.direction, nightSky.sizeFull, nightSky.sizeStart, nightSky.exponent = vec3(0, 1, 0), 2, 3, 1
nightSky.color = rgb(1, 1, 1)
ac.addSkyExtraGradient(nightSky)

local applySky = ApplySky
function ApplySky(dt)
  local pollution = LightPollutionValue
  if UseGammaFix then LightPollutionValue = pollution * math.lerp(HAZE, 1, golden) end   -- clean air by day, golden dust at dusk
  applySky(dt)
  LightPollutionValue = pollution
  golden = math.lerpInvSat(SunDir.y, 0.32, 0.1) * math.lerpInvSat(SunDir.y, -0.12, 0)
  if UseGammaFix then nightSky.color:setLerp(rgb.colors.white, KAZE.nightSky, NightK) else nightSky.color:set(1, 1, 1) end
end

local function dimClouds(material, k)
  material.ambientColor:scale(k)
  material.extraDownlit:scale(k)
end
local cloudMaterials, cloudGlow = UpdateCloudMaterials, SetLightPollution
function UpdateCloudMaterials()
  cloudMaterials()
  if UseGammaFix and NightK > 0 then
    local k = math.lerp(1, KAZE.nightClouds, NightK)
    for _, name in ipairs({ 'Main', 'Bottom', 'Hovering', 'Spread' }) do dimClouds(CloudMaterials[name], k) end
  end
end
function SetLightPollution(cloud)
  cloudGlow(cloud)
  if UseGammaFix and NightK > 0 then cloud.extraDownlit:scale(math.lerp(1, KAZE.nightClouds, NightK)) end
end

local update = script.update
function script.update(dt)
  update(dt)
  gradeClassic()
end

local function shoot(params, main, size)
  local K = KAZE
  local key = size.x * 1e5 + size.y + (main and 0 or 0.5)
  local f = films[key]
  if not f then f = build(size) films[key] = f end
  local scale = 0.45 / GammaFixBrightnessOffset
  local near, far = Sim.cameraClipNear, Sim.cameraClipFar
  local tan = math.tan(params.cameraVerticalFOVRad / 2)
  local expose = K.exposure * (Sim.isFocusedOnInterior and K.cockpit or 1) * math.lerp(1, K.night, NightK)
  f.pDown.values.gScale, f.pDown.values.gCap = scale, K.cap
  f.pDown.values.gExposure:set(expose, K.adapt, -8, 4)
  f.pDown.textures['txEye.1'] = f.eyeA
  f.q1:updateWithShader(f.pDown)
  f.log:updateWithShader(f.pLog)
  f.logSoft:gaussianBlurFrom(f.log, 23)
  -- The eye takes about a second to get used to the light, a little less when it gets brighter
  local jump = f.fresh > 0 or RecentlyJumped > 0
  local dt = math.min(Sim.dt > 0 and params.dt or 0.016, 0.1)
  f.pEye.values.gRate:set(jump and 1 or 1 - math.exp(-dt * 3), jump and 1 or 1 - math.exp(-dt * 1.6))
  f.pEye.values.gShift = lastBrightness > 0 and BrightnessMultApplied > 0 and math.log(BrightnessMultApplied / lastBrightness, 2) or 0
  lastBrightness = BrightnessMultApplied
  f.pEye.textures['txWas.1'] = f.eyeA
  f.eyeB:updateWithShader(f.pEye)
  f.b1:gaussianBlurFrom(f.q1, 15)
  f.q2:updateWithShader(f.pQ2) f.b2:gaussianBlurFrom(f.q2, 15)
  f.q3:updateWithShader(f.pQ3) f.b3:gaussianBlurFrom(f.q3, 15)
  if K.line.z > 0 then
    f.pLamps.values.gExposure:set(expose, K.adapt, -8, 4)
    f.pLamps.textures['txEye.1'] = f.eyeB
    f.lamps:updateWithShader(f.pLamps)
    f.line:updateWithShader(f.pLine)
  end
  local shade = QUALITY > 0 and K.shade or 0
  if shade > 0 then
    f.pAO.values.gNF:set(near, far)
    f.pAO.values.gTan:set(tan * size.x / size.y, tan)
    f.ao:updateWithShader(f.pAO)
    f.aoSoft:updateWithShader(f.pAOBlur)
  end
  local v = f.pFinal.values
  f.pFinal.textures['txEye.1'] = f.eyeB
  v.gNF:set(near, far)
  -- The picture is finished here: the game only adds its lens effects, whatever filter is selected
  local grade = ac.getPostProcessingHDRColorMatrix()
  v.gScale, v.gShade, v.gHalo, v.gVignette, v.gOut = scale, shade, K.halo, K.vignette, 1 / math.max(0.05, grade.row1.x)
  v.gDeep:set(K.deep)
  v.gLine:set(K.line)
  params.tonemapFunction, params.tonemapGamma, params.tonemapExposure, params.autoExposureEnabled = 1, 1, 1, false
  v.gExposure:set(expose, K.adapt, -8, 4)
  v.gKnee:set(K.knee)
  v.gLocal:set(math.lerp(K.localk, K.nightLocal, NightK), math.lerp(K.localDown, K.nightDown, NightK), K.localUp)
  v.gFilm:set(K.punch, 1 + (math.lerp(math.lerp(K.sat, K.satGolden, golden), K.satNight, NightK) - 1) * COLOR)
  v.gTint:setLerp(vecOne, K.tintGolden, golden * CurrentConditions.clear):mul(K.tint)
  f.out:updateWithShader(f.pFinal)
  f.eyeA, f.eyeB = f.eyeB, f.eyeA
  f.fresh = f.fresh - 1
  return f.out
end

table.insert(OnResolutionChange, function() table.clear(films) end)

if FILM then
  local own   -- what the filter had asked for, given back if the film stops
  ac.onPostProcessing(function(params, exposure, main, updateExposure, size)
    if not UseGammaFix or broken then
      if own then params.tonemapFunction, params.tonemapGamma, params.tonemapExposure, params.autoExposureEnabled = own[1], own[2], own[3], own[4] end
      own = nil
      return nil
    end
    own = own or { params.tonemapFunction, params.tonemapGamma, params.tonemapExposure, params.autoExposureEnabled }
    local ok, res = pcall(shoot, params, main, size)
    if ok then return res end
    broken = true
    ac.log('Kaze: film pipeline unavailable: ' .. tostring(res))
    Overrides.gamma = false
    return nil
  end)
end
ac.log('Kaze ' .. VERSION .. ': ready, film ' .. tostring(FILM) .. ', linear ' .. tostring(UseGammaFix))
