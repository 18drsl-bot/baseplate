-- Terrain Converter + Grass Color | LocalScript in StarterPlayerScripts
-- For your own Roblox experience. Terrain snapshots restore generated regions on OFF.

local Players = game:GetService("Players")
local UIS = game:GetService("UserInputService")
local RunService = game:GetService("RunService")
local player = Players.LocalPlayer
local PlayerGui = player:WaitForChild("PlayerGui")
local terrain = workspace:WaitForChild("Terrain")
local isTouch = UIS.TouchEnabled

local env = _G
if type(env.TerrainGUIUnload) == "function" then env.TerrainGUIUnload() end

-- ============================================================
-- CLEAN UP A PREVIOUS RUN
-- ============================================================

if env.TerrainGUIConns then
	for _, c in ipairs(env.TerrainGUIConns) do
		pcall(function() c:Disconnect() end)
	end
end
env.TerrainGUIConns = {}
if env.TerrainAutoConverter then
	pcall(function() env.TerrainAutoConverter:Disconnect() end)
	env.TerrainAutoConverter = nil
end
local oldGui = PlayerGui:FindFirstChild("TerrainGUI")
if oldGui then oldGui:Destroy() end

local function track(conn)
	table.insert(env.TerrainGUIConns, conn)
	return conn
end

-- All spawned grass pieces live in this folder
local oldGrass = workspace:FindFirstChild("TerrainGrassBlades")
if oldGrass then oldGrass:Destroy() end
local grassFolder = Instance.new("Folder")
grassFolder.Name = "TerrainGrassBlades"
grassFolder.Parent = workspace

-- Remembers local baseplate visibility for exact restoration
env.TerrainOrigTrans = setmetatable({}, { __mode = "k" })
local origTrans = env.TerrainOrigTrans

-- ============================================================
-- SETTINGS
-- ============================================================

local CHUNK         = 128                       -- ground is generated in squares this wide
local FILL_DEPTH    = 8                         -- ground layer thickness
local AMP_MAX       = 8                         -- deepest bump any Chop setting can make
local BUDGET        = 0.004                     -- max seconds of terrain work per frame

-- Optional small grass pieces; native grass texture is the default
local GRASS_SIZE      = Vector3.new(0.08, 0.24, 0.08)           -- size of each grass piece
local GRASS_COLOR     = Color3.fromRGB(99, 95, 98)         -- #635F62
local GRASS_PER_CHUNK = isTouch and 45 or 80               -- pieces per 128x128 square
local GRASS_RADIUS    = isTouch and 100 or 160             -- grass pieces only exist this close to you

-- Drop = how far the actual baseplates and generated terrain move down from their original height
local MAX_DROP = 1000 -- maximum custom drop in studs
-- Chop = how bumpy grass is. Bumps only dip DOWN from the level top, so nothing pokes above the floor.
local CHOPS = {
	{ name = "Off",  amp = 0, scale = 48, cell = 16 },
	{ name = "Low",  amp = 2, scale = 48, cell = 16 },
	{ name = "Med",  amp = 4, scale = 32, cell = 16 },
	{ name = "High", amp = 7, scale = 22, cell = 8  },
}
local UNLOAD_MARGIN = 768                       -- ground this far past your range gets removed
local RMIN          = 256
local RMAX          = isTouch and 2000 or 4000  -- slider limits (studs)
local DEFAULT_RANGE = isTouch and 800 or 1500

-- ============================================================
-- MATERIALS (all are real terrain materials, so FillBlock works)
-- ============================================================

local MATS = {
	{ label = "Grass",          mat = Enum.Material.Grass,    color = GRASS_COLOR   },
	{ label = "Smooth Plastic", partMat = Enum.Material.SmoothPlastic, mat = Enum.Material.Concrete, color = Color3.fromRGB(185, 183, 180) },
	{ label = "Plastic",        partMat = Enum.Material.Plastic, mat = Enum.Material.Pavement, color = Color3.fromRGB(170, 168, 165) },
	{ label = "Sand",           mat = Enum.Material.Sand,     color = Color3.fromRGB(198, 172, 120) },
	{ label = "Clear",          mat = nil,                    color = Color3.fromRGB(100, 180, 220) },
	{ label = "Diamond", partMat = Enum.Material.DiamondPlate, mat = Enum.Material.Glacier, color = Color3.fromRGB(200, 225, 240) },
    { label = "Wood Planks", mat = Enum.Material.WoodPlanks, color = Color3.fromRGB(172,148,108) },
    { label = "Brick", mat = Enum.Material.Brick, color = Color3.fromRGB(138,97,73) },
    { label = "Cobblestone", mat = Enum.Material.Cobblestone, color = Color3.fromRGB(134,134,118) },
    { label = "Rock", mat = Enum.Material.Rock, color = Color3.fromRGB(99,100,102) },
    { label = "Snow", mat = Enum.Material.Snow, color = Color3.fromRGB(235,253,255) },
    { label = "Asphalt", mat = Enum.Material.Asphalt, color = Color3.fromRGB(80,84,84) },
    { label = "Ice", mat = Enum.Material.Ice, color = Color3.fromRGB(204,210,223) },
    { label = "Mud", mat = Enum.Material.Mud, color = Color3.fromRGB(121,112,98) },
}

-- ============================================================
-- STATE
-- ============================================================

local unloaded = false
local state = {
	material = Enum.Material.Grass,
	label = "Grass",
	range = DEFAULT_RANGE,
	active = false,        -- true while ground is being generated
	cleared = false,       -- true after switching OFF
	decor = false,          -- optional fine grass pieces (off by default)
	drop = 2.2,            -- default drop in studs; editable in GUI
	chopIdx = 1,           -- CHOPS[1] = flat ground
	floorY = 0,            -- height of the floor you stand on
	topY = 0,              -- height of the level ground top (bumps dip below this)
	hadPlate = false,
	needHide = true,
}
local grassColor, displayColor = GRASS_COLOR, GRASS_COLOR
local baseplateColor = GRASS_COLOR
local manualBaseplateColor = GRASS_COLOR
local useOriginalPlateColors = false
local originalPlateMaterials = setmetatable({}, {__mode = "k"})
local colorTarget = "Baseplates"
local originalPlateColors = setmetatable({}, {__mode = "k"})
local rainbow = false
local originalColors = {}
for _, m in ipairs(MATS) do
 if m.mat then originalColors[m.mat] = terrain:GetMaterialColor(m.mat) end
end
local plates = {}          -- set of baseplate parts: part -> true
local originalPlateCFrames = setmetatable({}, {__mode = "k"})
local built = {}           -- chunk key -> { x, y, z, mat }
local builtCount = 0
local grass = {}           -- chunk key -> { folder, x, z, amp, top, chop }
local queue, qi = {}, 1    -- pending work, nearest chunks first
local dirty, announce = false, false
local lastFocus = nil
local planTimer, statusTimer = 0, 0

-- ============================================================
-- GUI
-- ============================================================

local C = {
	bg      = Color3.fromRGB(10, 20, 45),
	title   = Color3.fromRGB(20, 50, 100),
	border  = Color3.fromRGB(50, 100, 200),
	btn     = Color3.fromRGB(20, 40, 85),
	btnSel  = Color3.fromRGB(40, 90, 200),
	btnText = Color3.fromRGB(120, 160, 220),
	text    = Color3.fromRGB(200, 225, 255),
	sub     = Color3.fromRGB(100, 150, 220),
	track   = Color3.fromRGB(25, 45, 90),
	fill    = Color3.fromRGB(50, 120, 230),
	knob    = Color3.fromRGB(180, 210, 255),
	accent  = Color3.fromRGB(35, 90, 200),
	good    = Color3.fromRGB(60, 200, 120),
	warn    = Color3.fromRGB(240, 190, 70),
	bad     = Color3.fromRGB(240, 100, 100),
}

local function make(class, props, parent)
	local o = Instance.new(class)
	for k, v in pairs(props) do o[k] = v end
	o.Parent = parent
	return o
end
local function round(parent, r)
	return make("UICorner", { CornerRadius = UDim.new(0, r) }, parent)
end
local function outline(parent, color)
	return make("UIStroke", { Color = color, Thickness = 1 }, parent)
end

-- Bigger touch targets on phones / tablets
local W   = isTouch and 320 or 310
local P   = 10
local TH  = isTouch and 42 or 36
local TW  = W - P * 2
local HIT = isTouch and 34 or 22
local KS  = isTouch and 24 or 16
local BH  = isTouch and 38 or 28
local GAP = isTouch and 6 or 5
local AH  = isTouch and 40 or 32
local FS  = isTouch and 12 or 11
local CB  = isTouch and 32 or 24

local tabH = 40
local matLabelY = tabH + 5
local BY = matLabelY + 18
local applyY = BY + math.ceil(#MATS / 2) * (BH + GAP) + 4
local row2Y = applyY + AH + GAP
local statusY = math.max(row2Y + AH + 12, tabH + 252)
local rangeY = statusY + 34
local hitY = rangeY + 18
local fullH = TH + hitY + HIT + 10

local sg = make("ScreenGui", {
	Name = "TerrainGUI",
	ResetOnSpawn = false,
	IgnoreGuiInset = true,
	ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
}, PlayerGui)

local main = make("Frame", {
	Name = "Main",
	Size = UDim2.new(0, W, 0, fullH),
	Position = UDim2.new(1, -(W + 10), 0, 10),
	BackgroundColor3 = C.bg,
	BorderSizePixel = 0,
	Active = true,
}, sg)
round(main, 10)
outline(main, C.border)

-- Shrinks the whole window on small screens so it always fits
local uiScale = make("UIScale", { Scale = 1 }, main)

local titleBar = make("Frame", {
 Active = true,
	Size = UDim2.new(1, 0, 0, TH),
	BackgroundColor3 = C.title,
	BorderSizePixel = 0,
}, main)
round(titleBar, 10)
make("Frame", {
	Size = UDim2.new(1, 0, 0, 12),
	Position = UDim2.new(0, 0, 1, -12),
	BackgroundColor3 = C.title,
	BorderSizePixel = 0,
}, titleBar)
make("TextLabel", {
	Size = UDim2.new(1, -(2 * CB + 92), 1, 0),
	Position = UDim2.new(0, 10, 0, 0),
	BackgroundTransparency = 1,
	Text = "Terrain Converter",
	TextColor3 = C.text,
	Font = Enum.Font.GothamBold,
	TextSize = isTouch and 14 or 13,
	TextXAlignment = Enum.TextXAlignment.Left,
}, titleBar)

local colBtn = make("TextButton", {
	Size = UDim2.new(0, CB, 0, CB),
	Position = UDim2.new(1, -(2 * CB + 12), 0.5, -CB / 2),
	BackgroundColor3 = Color3.fromRGB(30, 60, 120),
	BorderSizePixel = 0,
	Text = "-",
	TextColor3 = C.text,
	Font = Enum.Font.GothamBold,
	TextSize = 18,
}, titleBar)
round(colBtn, 6)

local closeBtn = make("TextButton", {
	Size = UDim2.new(0, CB, 0, CB),
	Position = UDim2.new(1, -(CB + 6), 0.5, -CB / 2),
	BackgroundColor3 = Color3.fromRGB(150, 45, 55),
	BorderSizePixel = 0,
	Text = "X",
	TextColor3 = Color3.fromRGB(255, 225, 225),
	Font = Enum.Font.GothamBold,
	TextSize = isTouch and 15 or 13,
}, titleBar)
round(closeBtn, 6)
local powerBtn = make("TextButton", {
 Size = UDim2.fromOffset(56, CB),
 Position = UDim2.new(1, -(2 * CB + 74), 0.5, -CB / 2),
 BackgroundColor3 = C.good, Text = "ON", TextColor3 = C.bg,
 Font = Enum.Font.GothamBold, TextSize = 12, BorderSizePixel = 0,
}, titleBar)
round(powerBtn, 6)


local content = make("Frame", {
	Name = "Content",
	Size = UDim2.new(1, 0, 1, -TH),
	Position = UDim2.new(0, 0, 0, TH),
	BackgroundTransparency = 1,
}, main)

make("TextLabel", {
	Size = UDim2.new(1, -P * 2, 0, 14),
	Position = UDim2.new(0, P, 0, rangeY),
	BackgroundTransparency = 1,
	Text = "RANGE (STUDS)",
	TextColor3 = C.sub,
	Font = Enum.Font.Gotham,
	TextSize = 10,
	TextXAlignment = Enum.TextXAlignment.Left,
}, content)

local rangeVal = make("TextLabel", {
	Size = UDim2.new(0, 60, 0, 14),
	Position = UDim2.new(1, -P - 60, 0, rangeY),
	BackgroundTransparency = 1,
	Text = "",
	TextColor3 = C.text,
	Font = Enum.Font.GothamBold,
	TextSize = 11,
	TextXAlignment = Enum.TextXAlignment.Right,
}, content)

-- Tall invisible hit area so a finger can grab the slider easily
local sliderHit = make("Frame", {
	Size = UDim2.new(0, TW, 0, HIT),
	Position = UDim2.new(0, P, 0, hitY),
	BackgroundTransparency = 1,
	Active = true,
}, content)

local sliderTrack = make("Frame", {
	Size = UDim2.new(1, 0, 0, 8),
	Position = UDim2.new(0, 0, 0.5, -4),
	BackgroundColor3 = C.track,
	BorderSizePixel = 0,
}, sliderHit)
round(sliderTrack, 4)

local sliderFill = make("Frame", {
	Size = UDim2.new(0.3, 0, 1, 0),
	BackgroundColor3 = C.fill,
	BorderSizePixel = 0,
}, sliderTrack)
round(sliderFill, 4)

local knob = make("TextButton", {
	Size = UDim2.new(0, KS, 0, KS),
	AnchorPoint = Vector2.new(0.5, 0.5),
	Position = UDim2.new(0.3, 0, 0.5, 0),
	BackgroundColor3 = C.knob,
	BorderSizePixel = 0,
	Text = "",
	ZIndex = 5,
}, sliderTrack)
round(knob, KS / 2)

local terrainPage = make("Frame", {
 Size = UDim2.new(1, 0, 1, 0), BackgroundTransparency = 1,
}, content)
local colorPage = make("Frame", {
 Size = UDim2.new(1, 0, 1, 0), BackgroundTransparency = 1, Visible = false,
}, content)
local function tab(text, x)
 local b = make("TextButton", {
  Size = UDim2.new(0.5, -13, 0, 30), Position = UDim2.new(x, P, 0, 5),
  BackgroundColor3 = C.btn, TextColor3 = C.text, Text = text,
  Font = Enum.Font.GothamBold, TextSize = 13, BorderSizePixel = 0,
 }, content)
 round(b, 7)
 return b
end
local terrainTab, colorTab = tab("Terrain", 0), tab("Color", 0.5)
local function showTab(color)
 terrainPage.Visible = not color
 colorPage.Visible = color
 terrainTab.BackgroundColor3 = color and C.btn or C.btnSel
 colorTab.BackgroundColor3 = color and C.btnSel or C.btn
end
track(terrainTab.Activated:Connect(function() showTab(false) end))
track(colorTab.Activated:Connect(function() showTab(true) end))
showTab(false)

make("TextLabel", {
	Size = UDim2.new(1, -P * 2, 0, 14),
	Position = UDim2.new(0, P, 0, matLabelY),
	BackgroundTransparency = 1,
	Text = "MATERIAL",
	TextColor3 = C.sub,
	Font = Enum.Font.Gotham,
	TextSize = 10,
	TextXAlignment = Enum.TextXAlignment.Left,
}, terrainPage)

local BW = (TW - 6) / 2
local matBtns = {}
for i, m in ipairs(MATS) do
	local col = (i - 1) % 2
	local row = math.floor((i - 1) / 2)
	local b = make("TextButton", {
		Size = UDim2.new(0, BW, 0, BH),
		Position = UDim2.new(0, P + col * (BW + 6), 0, BY + row * (BH + GAP)),
		BackgroundColor3 = C.btn,
		BorderSizePixel = 0,
		Text = m.label,
		TextColor3 = C.btnText,
		Font = Enum.Font.Gotham,
		TextSize = FS,
	}, terrainPage)
	round(b, 6)
	outline(b, Color3.fromRGB(35, 70, 140))
	matBtns[i] = b
end

local refreshBtn = make("TextButton", {
	Size = UDim2.new(0, BW, 0, AH),
	Position = UDim2.new(0, P, 0, applyY),
	BackgroundColor3 = C.accent,
	BorderSizePixel = 0,
	Text = "Refresh",
	TextColor3 = Color3.fromRGB(220, 240, 255),
	Font = Enum.Font.GothamBold,
	TextSize = FS + 1,
}, terrainPage)
round(refreshBtn, 7)

local decorBtn = make("TextButton", {
	Size = UDim2.new(0, BW, 0, AH),
	Position = UDim2.new(0, P + BW + 6, 0, applyY),
	BackgroundColor3 = C.btn,
	BorderSizePixel = 0,
	Text = "",
	TextColor3 = C.text,
	Font = Enum.Font.Gotham,
	TextSize = FS,
}, terrainPage)
round(decorBtn, 7)
outline(decorBtn, Color3.fromRGB(35, 70, 140))

-- Drop label stays outside the numeric input box.
local dropPanel = make("Frame", {
    Size = UDim2.new(0, BW, 0, AH),
    Position = UDim2.new(0, P, 0, row2Y),
    BackgroundColor3 = C.btn, BorderSizePixel = 0,
}, terrainPage)
round(dropPanel, 7)
outline(dropPanel, Color3.fromRGB(35, 70, 140))
make("TextLabel", {
    Size = UDim2.new(0.46, -4, 1, 0),
    Position = UDim2.fromOffset(6, 0),
    BackgroundTransparency = 1,
    Text = "Drop", TextColor3 = C.text,
    Font = Enum.Font.Gotham, TextSize = FS,
    TextXAlignment = Enum.TextXAlignment.Left,
}, dropPanel)
local dropBox = make("TextBox", {
    Size = UDim2.new(0.54, -8, 1, -8),
    Position = UDim2.new(0.46, 2, 0, 4),
    BackgroundColor3 = C.track, BorderSizePixel = 0,
    Text = tostring(state.drop), TextColor3 = C.text,
    Font = Enum.Font.GothamBold, TextSize = FS + 1,
    ClearTextOnFocus = false, MultiLine = false,
    TextEditable = true, TextXAlignment = Enum.TextXAlignment.Left,
}, dropPanel)
round(dropBox, 5)

local chopBtn = make("TextButton", {
	Size = UDim2.new(0, BW, 0, AH),
	Position = UDim2.new(0, P + BW + 6, 0, row2Y),
	BackgroundColor3 = C.btn,
	BorderSizePixel = 0,
	Text = "",
	TextColor3 = C.text,
	Font = Enum.Font.Gotham,
	TextSize = FS,
}, terrainPage)
round(chopBtn, 7)
outline(chopBtn, Color3.fromRGB(35, 70, 140))

local statusLbl = make("TextLabel", {
	Size = UDim2.new(0, TW, 0, 32),
	Position = UDim2.new(0, P, 0, statusY),
	BackgroundTransparency = 1,
	Text = "Starting...",
	TextColor3 = C.good,
	Font = Enum.Font.Gotham,
	TextSize = isTouch and 11 or 10,
	TextWrapped = true,
	TextYAlignment = Enum.TextYAlignment.Top,
}, content)

local function setStatus(text, color)
	statusLbl.Text = text
	statusLbl.TextColor3 = color or C.good
end

-- HSV picker: no external images or libraries.
local function restorePlateColors()
 for p, color in pairs(originalPlateColors) do
  if p.Parent then p.Color = color end
 end
 for p, material in pairs(originalPlateMaterials) do
  if p.Parent then p.Material = material end
  originalPlateMaterials[p] = nil
 end
end

local function showAndColorPlate(p, color)
 if not p.Parent then return end
 if origTrans[p] == nil then origTrans[p] = p.LocalTransparencyModifier end
 p.LocalTransparencyModifier = 0
 if originalPlateColors[p] == nil then originalPlateColors[p] = p.Color end
 if originalPlateMaterials[p] == nil then originalPlateMaterials[p] = p.Material end
 for _, m in ipairs(MATS) do
  if m.mat == state.material then
   local material = m.partMat or m.mat
   if p.Material ~= material then p.Material = material end
   break
  end
 end
 p.Color = useOriginalPlateColors and originalPlateColors[p] or color
end

local function applyPickerColor(color)
 if colorTarget == "Baseplates" then
  baseplateColor = color
  if not state.active or state.material == nil then return end
  for p in pairs(plates) do showAndColorPlate(p, color) end
  -- Match the generated surface, which can otherwise cover the colored plate.
  terrain:SetMaterialColor(state.material, color)
  for _, g in pairs(grass) do
   for _, blade in ipairs(g.folder:GetChildren()) do blade.Color = color end
  end
 else
  displayColor = color
  if not state.active or state.material ~= Enum.Material.Grass then return end
  terrain:SetMaterialColor(Enum.Material.Grass, color)
  for _, g in pairs(grass) do
   for _, blade in ipairs(g.folder:GetChildren()) do blade.Color = color end
  end
 end
end

local function selectedColor()
 return colorTarget == "Baseplates" and baseplateColor or displayColor
end

local function createPicker()
 local pickerBackground = C.title
 local pickerButton = C.btn
 -- Keep the tabs, status and range slider fixed while the color tools scroll.
 local colorScroll = make("ScrollingFrame", {
  Name = "ColorTools", Position = UDim2.fromOffset(0, tabH),
  Size = UDim2.new(1, 0, 0, statusY - tabH - 6),
  BackgroundTransparency = 1, BorderSizePixel = 0,
  CanvasSize = UDim2.fromOffset(0, 505),
  ScrollBarThickness = 5, ScrollBarImageColor3 = C.fill,
  ScrollingDirection = Enum.ScrollingDirection.Y,
  VerticalScrollBarInset = Enum.ScrollBarInset.ScrollBar,
  ClipsDescendants = true,
 }, colorPage)
 local card = make("Frame", {
  Position = UDim2.fromOffset(P, 4), Size = UDim2.new(1, -2 * P, 0, 199),
  BackgroundColor3 = pickerBackground, BorderSizePixel = 0,
 }, colorScroll)
 round(card, 12)
 outline(card, C.border)
 make("TextLabel", {
  Position = UDim2.fromOffset(10, 4), Size = UDim2.new(1, -90, 0, 20),
  BackgroundTransparency = 1, Text = "COLOR PICKER", TextColor3 = C.text,
  Font = Enum.Font.GothamBold, TextSize = 12, TextXAlignment = Enum.TextXAlignment.Left,
 }, card)
 local sv = make("Frame", {
  Position = UDim2.fromOffset(10, 29), Size = UDim2.new(1, -52, 0, 126),
  BackgroundColor3 = Color3.fromHSV(0, 1, 1), BorderSizePixel = 0, Active = true, ClipsDescendants = true,
 }, card)
 round(sv, 8)
 outline(sv, C.border)
 local function gradient(parent, color, rotation)
  local f = make("Frame", {Size = UDim2.fromScale(1,1), BackgroundColor3 = color, BorderSizePixel = 0}, parent)
  round(f, 8)
  make("UIGradient", {Rotation = rotation, Transparency = NumberSequence.new(0,1)}, f)
 end
 gradient(sv, Color3.new(1,1,1), 0)
 gradient(sv, Color3.new(0,0,0), -90)
 local dot = make("Frame", {AnchorPoint=Vector2.new(.5,.5), Size=UDim2.fromOffset(13,13), BackgroundColor3=Color3.new(1,1,1), BorderSizePixel=0, ZIndex=4}, sv)
 round(dot, 8); outline(dot, Color3.new(0,0,0))
 local hue = make("Frame", {Position=UDim2.new(1,-33,0,29), Size=UDim2.fromOffset(23,126), BackgroundColor3=Color3.new(1,1,1), BorderSizePixel=0, Active=true}, card)
 round(hue, 9)
 outline(hue, C.border)
 local keys = {}
 for i=0,6 do keys[#keys+1]=ColorSequenceKeypoint.new(i/6,Color3.fromHSV(i/6,1,1)) end
 make("UIGradient", {Rotation=90, Color=ColorSequence.new(keys)}, hue)
 local marker = make("Frame", {AnchorPoint=Vector2.new(.5,.5), Size=UDim2.new(1,4,0,5), BackgroundColor3=Color3.new(1,1,1), BorderSizePixel=0, ZIndex=4}, hue)
 round(marker, 3); outline(marker, Color3.new(0,0,0))
 local fields = {}
 for i=1,4 do
  local x = i==4 and .59 or (i-1)*.19
  local w = i==4 and .41 or .19
  local f = make("TextBox", {Position=UDim2.new(x,10,0,164), Size=UDim2.new(w,-(i==4 and 20 or 14),0,27), BackgroundColor3=C.btn, TextColor3=C.text, TextSize=12, Font=Enum.Font.GothamBold, ClearTextOnFocus=false, BorderSizePixel=0}, card)
  round(f,6); outline(f, C.border); fields[i]=f
 end
 local rb = make("TextButton", {Position=UDim2.fromOffset(P,211), Size=UDim2.new(.5,-P-3,0,35), BackgroundColor3=pickerButton, TextColor3=C.text, Text="Rainbow: OFF", Font=Enum.Font.GothamBold, TextSize=13, BorderSizePixel=0}, colorScroll)
 round(rb, 8)
 outline(rb, C.border)
 local targetBtn = make("TextButton", {
  Position=UDim2.new(.5,3,0,211), Size=UDim2.new(.5,-P-3,0,35),
  BackgroundColor3=C.btnSel, TextColor3=C.text, Text="Baseplates",
  Font=Enum.Font.GothamBold, TextSize=12, BorderSizePixel=0,
 }, colorScroll)
 round(targetBtn,8)
 outline(targetBtn, C.border)
 -- New tools, styled using the same blue palette.
 local function panel(y, height)
  local f = make("Frame", {
   Position = UDim2.fromOffset(P, y), Size = UDim2.new(1, -2*P, 0, height),
   BackgroundColor3 = C.title, BorderSizePixel = 0,
  }, colorScroll)
  round(f, 9); outline(f, C.border)
  return f
 end
 local function caption(parent, text, x, y, width)
  return make("TextLabel", {
   Position = UDim2.fromOffset(x,y), Size = UDim2.new(1,width,0,18),
   BackgroundTransparency = 1, Text = text, TextColor3 = C.text,
   Font = Enum.Font.GothamBold, TextSize = 11, TextXAlignment = Enum.TextXAlignment.Left,
  }, parent)
 end
 local function tool(parent, text, pos, size)
  local btn = make("TextButton", {
   Position = pos, Size = size, BackgroundColor3 = C.btn,
   TextColor3 = C.text, Text = text, Font = Enum.Font.GothamBold,
   TextSize = 11, BorderSizePixel = 0,
  }, parent)
  round(btn, 6); outline(btn, C.border)
  return btn
 end
 local previewPanel = panel(254, 42)
 local preview = make("Frame", {
  Position = UDim2.fromOffset(8,8), Size = UDim2.fromOffset(36,26),
  BackgroundColor3 = selectedColor(), BorderSizePixel = 0,
 }, previewPanel)
 round(preview,6); outline(preview,C.border)
 local previewText = caption(previewPanel, "", 52, 12, -60)

 local presetPanel = panel(304, 76)
 caption(presetPanel, "PRESET COLORS", 8, 2, -16)
 local presets = {
  Color3.fromRGB(255,255,255), Color3.fromRGB(99,95,98), Color3.fromRGB(15,15,15),
  Color3.fromRGB(239,68,68), Color3.fromRGB(249,115,22), Color3.fromRGB(250,204,21),
  Color3.fromRGB(34,197,94), Color3.fromRGB(20,184,166), Color3.fromRGB(56,189,248),
  Color3.fromRGB(59,130,246), Color3.fromRGB(168,85,247), Color3.fromRGB(236,72,153),
 }
 local presetBtns = {}
 for i,color in ipairs(presets) do
  local col,row = (i-1)%6,math.floor((i-1)/6)
  local b = tool(presetPanel,"",UDim2.new(col/6,5,0,23+row*24),UDim2.new(1/6,-10,0,20))
  b.BackgroundColor3 = color; presetBtns[i] = b
 end

 local savedPanel = panel(388, 70)
 caption(savedPanel, "SAVED COLORS (SESSION)", 8, 2, -16)
 local saved, slots, nextSlot = {}, {}, 1
 for i=1,4 do
  slots[i] = tool(savedPanel,tostring(i),UDim2.new((i-1)/4,5,0,23),UDim2.new(1/4,-10,0,34))
 end
 local saveBtn = tool(colorScroll,"Save to slot 1",UDim2.fromOffset(P,466),UDim2.new(1,-2*P,0,30))
 local resetBtn = tool(card,"Reset",UDim2.new(1,-76,0,4),UDim2.fromOffset(66,21))
 local randomBtn = tool(colorScroll,"Random Color",UDim2.fromOffset(P,504),UDim2.new(.5,-P-3,0,30))
 local speedBtn = tool(colorScroll,"Rainbow: 8s/cycle",UDim2.new(.5,3,0,504),UDim2.new(.5,-P-3,0,30))
 colorScroll.CanvasSize = UDim2.fromOffset(0,542)
 local speeds, speedIndex = {2,4,8,16,32}, 3
 local phase = 0
 local random = Random.new()
 local h,s,v = selectedColor():ToHSV()
 local function sync(color, preserveHSV)
  if not preserveHSV then h,s,v = color:ToHSV() end
  sv.BackgroundColor3 = Color3.fromHSV(h,1,1)
  dot.Position=UDim2.fromScale(s,1-v)
  marker.Position=UDim2.fromScale(.5,h)
  local vals={math.round(color.R*255),math.round(color.G*255),math.round(color.B*255),string.format("%02X%02X%02X",math.round(color.R*255),math.round(color.G*255),math.round(color.B*255))}
  for i,f in ipairs(fields) do if not f:IsFocused() then f.Text=tostring(vals[i]) end end
  preview.BackgroundColor3 = color
  previewText.Text = "#" .. vals[4] .. "  |  " .. vals[1] .. ", " .. vals[2] .. ", " .. vals[3]
 end
 local function manual(color, preserveHSV)
  rainbow=false; rb.Text="Rainbow: OFF"; rb.BackgroundColor3=pickerButton
  if colorTarget == "Baseplates" then useOriginalPlateColors = false; manualBaseplateColor = color else grassColor = color end
  applyPickerColor(color); sync(color, preserveHSV)
 end
 for i,b in ipairs(presetBtns) do
  local color = presets[i]
  track(b.Activated:Connect(function() manual(color) end))
 end
 for i,b in ipairs(slots) do
  local slot = i
  track(b.Activated:Connect(function()
   if saved[slot] then manual(saved[slot]) end
  end))
 end
 track(saveBtn.Activated:Connect(function()
  local color = selectedColor()
  saved[nextSlot] = color
  slots[nextSlot].BackgroundColor3 = color
  slots[nextSlot].TextColor3 = (color.R*.299+color.G*.587+color.B*.114 > .5) and Color3.new(0,0,0) or Color3.new(1,1,1)
  nextSlot = nextSlot%#slots+1
  saveBtn.Text = "Save to slot " .. nextSlot
 end))
 track(resetBtn.Activated:Connect(function()
  local best, bestArea = nil, -1
  for p in pairs(plates) do
   if p.Parent then
    local area = p.Size.X * p.Size.Z
    if area > bestArea then best, bestArea = p, area end
   end
  end
  local color = best and (originalPlateColors[best] or best.Color) or GRASS_COLOR
  rainbow = false; rb.Text = "Rainbow: OFF"; rb.BackgroundColor3 = pickerButton
  useOriginalPlateColors = true
  manualBaseplateColor = color
  if colorTarget == "Grass" then grassColor = color end
  applyPickerColor(color)
  sync(color)
 end))
 track(randomBtn.Activated:Connect(function()
  manual(Color3.fromHSV(random:NextNumber(),random:NextNumber(.45,1),random:NextNumber(.55,1)))
 end))
 track(speedBtn.Activated:Connect(function()
  speedIndex = speedIndex%#speeds+1
  speedBtn.Text = "Rainbow: " .. speeds[speedIndex] .. "s/cycle"
 end))
 local drag, touch
 local function update(input)
  local box=drag
  if not box or box.AbsoluteSize.Y==0 or box.AbsoluteSize.X==0 then return end
  local p=Vector2.new(input.Position.X,input.Position.Y)-box.AbsolutePosition
  local y=math.clamp(p.Y/box.AbsoluteSize.Y,0,1)
  if box==sv then s=math.clamp(p.X/box.AbsoluteSize.X,0,1); v=1-y else h=y end
  manual(Color3.fromHSV(h,s,v), true)
 end
 for _,box in ipairs({sv,hue}) do
  -- A transparent topmost hit target receives input above the gradients.
  local hit = make("TextButton", {
   Size = UDim2.fromScale(1,1), BackgroundTransparency=1, Text="",
   AutoButtonColor=false, BorderSizePixel=0, ZIndex=10, Active=true,
  }, box)
  track(hit.InputBegan:Connect(function(i)
   if i.UserInputType==Enum.UserInputType.MouseButton1 or i.UserInputType==Enum.UserInputType.Touch then
    drag=box; touch=i.UserInputType==Enum.UserInputType.Touch and i or nil; colorScroll.ScrollingEnabled=false; update(i)
   end
  end))
 end
 track(UIS.InputChanged:Connect(function(i)
  if drag and (touch and i==touch or not touch and i.UserInputType==Enum.UserInputType.MouseMovement) then update(i) end
 end))
 track(UIS.InputEnded:Connect(function(i)
  if drag and (touch and i==touch or not touch and i.UserInputType==Enum.UserInputType.MouseButton1) then drag=nil; touch=nil; colorScroll.ScrollingEnabled=true end
 end))
 track(UIS.WindowFocusReleased:Connect(function()
  drag=nil; touch=nil; colorScroll.ScrollingEnabled=true
 end))
 for j,f in ipairs(fields) do
  track(f.FocusLost:Connect(function()
   local color
   if j==4 then
    local hex=f.Text:gsub("#", "")
    if #hex==6 and hex:match("^%x+$") then color=Color3.fromRGB(tonumber(hex:sub(1,2),16),tonumber(hex:sub(3,4),16),tonumber(hex:sub(5,6),16)) end
   else
    local r,g,b=tonumber(fields[1].Text),tonumber(fields[2].Text),tonumber(fields[3].Text)
    if r and g and b then color=Color3.fromRGB(math.clamp(r,0,255),math.clamp(g,0,255),math.clamp(b,0,255)) end
   end
   if color then manual(color) else sync(selectedColor()) end
  end))
 end
 track(rb.Activated:Connect(function()
  rainbow=not rainbow; if rainbow then if colorTarget == "Baseplates" then useOriginalPlateColors = false end; phase=select(1,selectedColor():ToHSV()) end; rb.Text=rainbow and "Rainbow: ON" or "Rainbow: OFF"
  rb.BackgroundColor3=rainbow and C.btnSel or pickerButton
  if not rainbow then
   local color = colorTarget == "Baseplates" and manualBaseplateColor or grassColor
   applyPickerColor(color); sync(color)
  end
 end))
 track(targetBtn.Activated:Connect(function()
  rainbow=false; rb.Text="Rainbow: OFF"; rb.BackgroundColor3=pickerButton
  colorTarget = colorTarget == "Baseplates" and "Grass" or "Baseplates"
  targetBtn.Text = colorTarget
  if colorTarget == "Grass" then
   restorePlateColors()
   if state.active and state.material ~= nil then
    for p in pairs(plates) do
     if p.Parent then
      if origTrans[p] == nil then origTrans[p] = p.LocalTransparencyModifier end
      p.LocalTransparencyModifier = 1
     end
    end
   end
  else
   if state.active then
    for mat,color in pairs(originalColors) do terrain:SetMaterialColor(mat,color) end
   end
  end
  local color = colorTarget == "Baseplates" and manualBaseplateColor or grassColor
  applyPickerColor(color); sync(color)
 end))
 local elapsed=0
 track(RunService.Heartbeat:Connect(function(dt)
  if not rainbow or not state.active or state.material == nil or (colorTarget=="Grass" and state.material~=Enum.Material.Grass) then return end
  phase=(phase+dt/speeds[speedIndex])%1
  elapsed=elapsed+dt
  if elapsed<0.1 then return end
  elapsed=0
  local color=Color3.fromHSV(phase,0.85,1)
  applyPickerColor(color)
  if colorPage.Visible then sync(color) end
 end))
 sync(selectedColor())
end
createPicker()

-- ============================================================
-- BASEPLATES (found only to match the ground height and hide them)
-- ============================================================

local function nameLooksLikeFloor(name)
	local n = string.lower(name)
	return string.find(n, "baseplate", 1, true) ~= nil
		or string.find(n, "floor", 1, true) ~= nil
		or string.find(n, "ground", 1, true) ~= nil
end

local function isBaseplate(p)
	if not p:IsA("BasePart") or p:IsA("Terrain") or p:IsDescendantOf(grassFolder) then return false end
	if not p.Anchored or not p.CanCollide then return false end
	local s = p.Size
	if s.Y > 50 then return false end
	if math.abs(p.CFrame.UpVector.Y) < 0.9 then return false end
	return (s.X > 100 and s.Z > 100) or nameLooksLikeFloor(p.Name)
end

-- Always move from the saved original transform, never from the last drop.
local function applyPlateDrop(p)
    if not p.Parent or not p.Anchored then return end
    if originalPlateCFrames[p] == nil then
        originalPlateCFrames[p] = p.CFrame
    end
    local target = originalPlateCFrames[p] - Vector3.new(0, state.drop, 0)
    if p.CFrame ~= target then p.CFrame = target end
end

local function applyAllPlateDrops()
    for p in pairs(plates) do
        applyPlateDrop(p)
    end
end

local function restorePlatePositions()
    for p, original in pairs(originalPlateCFrames) do
        if p.Parent then p.CFrame = original end
        originalPlateCFrames[p] = nil
    end
end

-- Hide baseplate locally without changing its collision settings
local function hide(p)
 applyPlateDrop(p)
 -- Clear always hides the plate, regardless of the color-picker target.
 if state.material ~= nil and colorTarget == "Baseplates" then
  showAndColorPlate(p, baseplateColor)
  return
 end
	if origTrans[p] == nil then origTrans[p] = p.LocalTransparencyModifier end
	p.LocalTransparencyModifier = 1
end

local function hideAll()
	for p in pairs(plates) do
		if p.Parent then
			pcall(hide, p)
		else
			plates[p] = nil
		end
	end
end

-- Makes every baseplate visible again. Returns how many it restored.
local function restorePlates()
 restorePlatePositions()
 restorePlateColors()
	local n = 0
	for p in pairs(plates) do
		if p.Parent then
			local o = origTrans[p]
			if o ~= nil then p.LocalTransparencyModifier = o end
			origTrans[p] = nil
			n = n + 1
		else
			plates[p] = nil
		end
	end
	return n
end

local function scan()
	for _, d in ipairs(workspace:GetDescendants()) do
		if isBaseplate(d) then
            plates[d] = true
            if originalPlateColors[d] == nil then originalPlateColors[d] = d.Color end
        end
	end
end

-- Ground height = top of the biggest baseplate (or 0 if the game has none)
local function computeGround()
	local best, bestArea = nil, -1
	for p in pairs(plates) do
		if p.Parent then
			local s = p.Size
			if s.X * s.Z > bestArea then
				bestArea = s.X * s.Z
				best = p
			end
		else
			plates[p] = nil
		end
	end
	state.hadPlate = best ~= nil
	if best then
        -- Use the original transform so repeated edits cannot accumulate.
        local original = originalPlateCFrames[best] or best.CFrame
        local size = best.Size
        local halfHeight = (math.abs(original.RightVector.Y) * size.X
            + math.abs(original.UpVector.Y) * size.Y
            + math.abs(original.LookVector.Y) * size.Z) / 2
        state.floorY = original.Position.Y + halfHeight - state.drop
        state.topY = state.floorY
	else
		state.floorY = -state.drop
		state.topY = state.floorY
	end
end

-- ============================================================
-- ENDLESS GROUND
-- ============================================================

local function focusPoint()
	local ch = player.Character
	local hrp = ch and ch:FindFirstChild("HumanoidRootPart")
	if hrp then return hrp.Position end
	local cam = workspace.CurrentCamera
	if cam then return cam.CFrame.Position end
	return Vector3.new(0, 0, 0)
end

local function flatDist(a, b)
	local dx, dz = a.X - b.X, a.Z - b.Z
	return math.sqrt(dx * dx + dz * dz)
end

local function keyOf(cx, cz)
	return (cx + 20000) * 40001 + (cz + 20000)
end

-- Bump strength for the current material (only grass is choppy)
local function currentAmp()
	if state.material == Enum.Material.Grass then
		return CHOPS[state.chopIdx].amp
	end
	return 0
end

-- How far the grass dips below the level top at this spot (same formula the ground uses)
local function bumpDepth(wx, wz, amp, scale)
	local v = math.noise(wx / scale, wz / scale, 0.37) * 1.2
		+ math.noise(wx / (scale * 0.4), wz / (scale * 0.4), 5.11) * 0.6
	return amp * math.clamp(v + 0.5, 0, 1)
end

local function clearGrass()
	for k, g in pairs(grass) do
		pcall(function() g.folder:Destroy() end)
		grass[k] = nil
	end
end

-- Scatters grass pieces over one chunk (same random layout every time for the same chunk)
local function spawnGrass(key, cx, cz)
	local amp = currentAmp()
	local rng = Random.new(key)
	local folder = Instance.new("Folder")
	folder.Name = "G" .. key
	for _ = 1, GRASS_PER_CHUNK do
		local x = cx + (rng:NextNumber() - 0.5) * CHUNK
		local z = cz + (rng:NextNumber() - 0.5) * CHUNK
		-- Place optional short blades on the generated grass surface
		local y = state.topY - bumpDepth(x,z,amp,CHOPS[state.chopIdx].scale) + GRASS_SIZE.Y / 2
		local p = Instance.new("Part")
		p.Name = "Grass"
		p.Size = GRASS_SIZE
		p.CFrame = CFrame.new(x, y, z) * CFrame.Angles(0, rng:NextNumber() * math.pi * 2, 0)
		p.Anchored = true
		p.CanCollide = false   -- so you walk through it instead of tripping
		p.CanQuery = false
		p.CanTouch = false
		p.Material = Enum.Material.Grass
		p.Color = colorTarget == "Baseplates" and baseplateColor or displayColor
		p.CastShadow = false
		p.Parent = folder
	end
	folder.Parent = grassFolder
	grass[key] = { folder = folder, x = cx, z = cz, amp = amp, top = state.topY, chop = state.chopIdx }
end

-- Works out which chunks to add (nearest first) and which far ones to remove
local function plan(f)
	lastFocus = f
	queue, qi = {}, 1
	local R = state.range
	local mat, amp = state.material, currentAmp()
	local span = math.ceil(R / CHUNK) + 1
	local fcx, fcz = math.floor(f.X / CHUNK), math.floor(f.Z / CHUNK)
	for cx = fcx - span, fcx + span do
		for cz = fcz - span, fcz + span do
			local x, z = cx * CHUNK + CHUNK / 2, cz * CHUNK + CHUNK / 2
			local dx, dz = x - f.X, z - f.Z
			local d = math.sqrt(dx * dx + dz * dz)
			if d <= R then
				local k = keyOf(cx, cz)
				local c = built[k]
				if not c or c.mat ~= mat or c.amp ~= amp then
					queue[#queue + 1] = { key = k, x = x, z = z, d = d }
				end
			end
		end
	end
	table.sort(queue, function(a, b) return a.d < b.d end)
	local ur = R + UNLOAD_MARGIN
	for k, c in pairs(built) do
		local dx, dz = c.x - f.X, c.z - f.Z
		if math.sqrt(dx * dx + dz * dz) > ur then
			queue[#queue + 1] = { key = k, unload = true }
		end
	end

	-- grass pieces: only near you, and only on grass ground
	local wantGrass = state.decor and mat == Enum.Material.Grass
	if wantGrass then
		local near = {}
		local gspan = math.ceil(GRASS_RADIUS / CHUNK) + 1
		for cx = fcx - gspan, fcx + gspan do
			for cz = fcz - gspan, fcz + gspan do
				local x, z = cx * CHUNK + CHUNK / 2, cz * CHUNK + CHUNK / 2
				local dx, dz = x - f.X, z - f.Z
				local d = math.sqrt(dx * dx + dz * dz)
				if d <= GRASS_RADIUS then
					local k = keyOf(cx, cz)
					local g = grass[k]
					if not g or g.amp ~= amp or g.top ~= state.topY or g.chop ~= state.chopIdx then
						near[#near + 1] = { key = k, x = x, z = z, d = d, grass = true }
					end
				end
			end
		end
		table.sort(near, function(a, b) return a.d < b.d end)
		for _, it in ipairs(near) do queue[#queue + 1] = it end
	end
	for k, g in pairs(grass) do
		local dx, dz = g.x - f.X, g.z - f.Z
		if not wantGrass or math.sqrt(dx * dx + dz * dz) > GRASS_RADIUS + 64 then
			queue[#queue + 1] = { key = k, ungrass = true }
		end
	end
end

-- Builds one chunk. Flat ground is a single block; choppy grass is a grid of columns.
-- Every column starts from the same level top and only dips down by its bump depth.
-- (FillBlock only, so it works anywhere FillBlock works.)
local function writeChunk(item, mat, amp, rebuild)
	local top = state.topY
	local yMin = top - FILL_DEPTH - AMP_MAX - 4
	local yMax = top + 4
	local x0, z0 = item.x - CHUNK / 2, item.z - CHUNK / 2

	if amp <= 0 then
		terrain:FillBlock(
			CFrame.new(item.x, top - FILL_DEPTH / 2, item.z),
			Vector3.new(CHUNK, FILL_DEPTH, CHUNK),
			mat
		)
		return yMin, yMax
	end

	if rebuild then
		-- clear everything above the lowest possible bump so older, higher ground doesn't stay behind
		local lo = top - AMP_MAX
		terrain:FillBlock(
			CFrame.new(item.x, (lo + yMax) / 2, item.z),
			Vector3.new(CHUNK, yMax - lo, CHUNK),
			Enum.Material.Air
		)
	end

	local cfg = CHOPS[state.chopIdx]
	local cell, scale = cfg.cell, cfg.scale
	local n = CHUNK / cell
	local bottom = top - amp - FILL_DEPTH
	for ix = 1, n do
		local wx = x0 + (ix - 0.5) * cell
		for iz = 1, n do
			local wz = z0 + (iz - 0.5) * cell
			local depth = bumpDepth(wx, wz, amp, scale)
			local h = (top - depth) - bottom
			terrain:FillBlock(CFrame.new(wx, bottom + h / 2, wz), Vector3.new(cell, h, cell), mat)
		end
	end
	return yMin, yMax
end

local function snapshot(item)
 local top=state.topY
 local corner=Vector3int16.new((item.x-CHUNK/2)/4,math.floor((top-32)/4),(item.z-CHUNK/2)/4)
 local last=Vector3int16.new(corner.X+CHUNK/4-1,math.ceil((top+8)/4)-1,corner.Z+CHUNK/4-1)
 return {region=terrain:CopyRegion(Region3int16.new(corner,last)), corner=corner}
end
local function restoreChunk(c)
 terrain:PasteRegion(c.backup.region,c.backup.corner,true)
end
local function restoreBuilt()
 local success=true
 for k,c in pairs(built) do
  local ok,err=pcall(restoreChunk,c)
  if ok then built[k]=nil; builtCount=builtCount-1 else success=false; warn(err) end
 end
 return success
end

local function processItem(item)
	if item.ungrass then
		local g = grass[item.key]
		if g then
			pcall(function() g.folder:Destroy() end)
			grass[item.key] = nil
		end
		return
	end
	if item.grass then
		if not state.decor or state.material ~= Enum.Material.Grass then return end
		local g = grass[item.key]
		if g then
			pcall(function() g.folder:Destroy() end)
			grass[item.key] = nil
		end
		local okG, eG = pcall(spawnGrass, item.key, item.x, item.z)
		if not okG then
			state.decor = false
			setStatus("Grass pieces off: " .. tostring(eG), C.bad)
			warn("[TerrainGUI] " .. tostring(eG))
		end
		return
	end
	if item.unload then
		local c = built[item.key]
		if c then
			local ok,err=pcall(restoreChunk,c)
			if ok then built[item.key]=nil; builtCount=builtCount-1 else warn(err) end
		end
		return
	end
	local mat, amp = state.material, currentAmp()
	local old = built[item.key]
	if old and old.mat == mat and old.amp == amp then return end
	local backup
 local ok,a,b=pcall(function()
  if old then restoreChunk(old); backup=old.backup else backup=snapshot(item) end
  return writeChunk(item,mat,amp,false)
 end)
	if ok then
		if not old then builtCount = builtCount + 1 end
		built[item.key] = { x = item.x, z = item.z, yMin = a, yMax = b, mat = mat, amp = amp, backup = backup }
		if state.needHide then
			state.needHide = false
			hideAll()
		end
	else
		-- Restore a partially written chunk if generation fails.
  if backup then pcall(restoreChunk,{backup=backup}) end
  -- stop instead of repeating the same error every frame
        restorePlates()
		state.active = false
		powerBtn.Text = "OFF"; powerBtn.BackgroundColor3 = C.bad
		announce = false
		queue, qi = {}, 1
		setStatus("Error: " .. tostring(a), C.bad)
		warn("[TerrainGUI] " .. tostring(a))
	end
end

local dropPending = false
local function beginBuild(label, wipe)
    dropPending = false
	state.cleared = false
	state.active = true
	state.label = label
	powerBtn.Text = "ON"
	powerBtn.BackgroundColor3 = C.good
    -- Clear is a transparent floor mode, not the OFF button.
    if state.material == nil then
        queue, qi = {}, 1
        announce, dirty = false, false
        clearGrass()
        if not restoreBuilt() then
            restorePlates()
            state.active = false
            powerBtn.Text = "OFF"
            powerBtn.BackgroundColor3 = C.bad
            setStatus("Could not restore terrain", C.bad)
            return
        end
        for mat, color in pairs(originalColors) do
            terrain:SetMaterialColor(mat, color)
        end
        restorePlateColors()
        hideAll()
        state.needHide = false
        setStatus("Clear: baseplates invisible, collision unchanged", C.good)
        return
    end
    for mat, color in pairs(originalColors) do
        if mat ~= state.material then terrain:SetMaterialColor(mat, color) end
    end
	for _,m in ipairs(MATS) do
  if m.mat==state.material and colorTarget=="Grass" then
   terrain:SetMaterialColor(m.mat,m.mat==Enum.Material.Grass and displayColor or m.color)
  end
 end
	state.needHide = true
	announce = true
	if wipe then
		if not restoreBuilt() then restorePlates(); state.active=false; powerBtn.Text="OFF"; powerBtn.BackgroundColor3=C.bad; setStatus("Could not restore terrain",C.bad); return end
		clearGrass()
	end
	applyAllPlateDrops()
	if colorTarget == "Baseplates" then applyPickerColor(baseplateColor) end
	dirty = true
	planTimer = 1   -- plan on the very next frame
	setStatus(label .. ": starting...", C.warn)
end

local function refreshAll(label)
	pcall(scan)
	computeGround()
	beginBuild(label, true)
end

-- Stop generation and restore only regions touched by this script.
local function clearAll()
 state.active=false; state.cleared=true; announce=false; queue,qi={},1
 powerBtn.Text="OFF"; powerBtn.BackgroundColor3=C.bad
 clearGrass()
 local shown=restorePlates()
 local restored=restoreBuilt()
 for mat,color in pairs(originalColors) do terrain:SetMaterialColor(mat,color) end
 return shown,restored
end
track(RunService.Heartbeat:Connect(function(dt)
	if not state.active or state.material == nil or dropPending then return end

	planTimer = planTimer + dt
	if planTimer >= 0.25 then
		planTimer = 0
		local f = focusPoint()
		if dirty or not lastFocus or flatDist(f, lastFocus) > 32 then
			dirty = false
			plan(f)
		end
	end

	if qi > #queue then
		if announce then
			announce = false
			setStatus(state.label .. ": ready - ground grows as you move (" .. builtCount .. " chunks)", C.good)
		end
		return
	end

	local t0 = os.clock()
	while qi <= #queue and os.clock() - t0 < BUDGET do
		local item = queue[qi]
		qi = qi + 1
		processItem(item)
		if not state.active then return end
	end

	if announce and qi <= #queue then
		statusTimer = statusTimer + dt
		if statusTimer > 0.2 then
			statusTimer = 0
			setStatus(state.label .. ": building (" .. (#queue - qi + 1) .. " left)", C.warn)
		end
	end
end))

-- ============================================================
-- BUTTONS
-- ============================================================

local selectedIdx = 1
local function highlight(i)
	matBtns[selectedIdx].BackgroundColor3 = C.btn
	matBtns[selectedIdx].TextColor3 = C.btnText
	selectedIdx = i
	matBtns[i].BackgroundColor3 = C.btnSel
	matBtns[i].TextColor3 = C.text
end

track(powerBtn.Activated:Connect(function()
 if state.active then
  local _,ok=clearAll()
  setStatus(ok and "OFF - original ground restored" or "OFF - restoration incomplete",ok and C.sub or C.bad)
 else
  for i,m in ipairs(MATS) do if m.mat==state.material then highlight(i); break end end
  refreshAll(state.label)
 end
end))

local function pick(i)
	highlight(i)
	local m = MATS[i]
    local wasClear = state.material == nil
    state.material = m.mat
    state.label = m.label
    if state.active then
        beginBuild(m.label, wasClear)
    else
        setStatus(m.label .. " selected - press ON", C.sub)
    end
end

for i = 1, #MATS do
	track(matBtns[i].Activated:Connect(function() pick(i) end))
end

track(refreshBtn.Activated:Connect(function()
	if not state.active then
		pcall(scan)
		computeGround()
		setStatus("Rescanned - press ON to build", C.warn)
	else
		refreshAll(MATS[selectedIdx].label)
	end
end))

local function refreshDecorText()
	decorBtn.Text = "Blades: " .. (state.decor and "On" or "Off")
end
refreshDecorText()
track(decorBtn.Activated:Connect(function()
	state.decor = not state.decor
	refreshDecorText()
	if state.active then
		dirty = true
		planTimer = 1   -- add or remove the grass pieces right away
	end
end))

-- Drop: move the floor immediately; rebuild terrain after typing settles.
local filteringDrop = false
local dropRevision = 0
local function updateDrop(value)
    value = math.clamp(value, 0, MAX_DROP)
    if value == state.drop then return end
    state.drop = value
    computeGround()
    dropRevision += 1
    local revision = dropRevision
    if not state.active then return end
    applyAllPlateDrops()
    dropPending = true
    -- Stop old-height generation while the input is being edited.
    queue, qi = {}, 1
    dirty, announce = false, false
    task.delay(0.2, function()
        if unloaded or not state.active or revision ~= dropRevision then return end
        computeGround()
        beginBuild(state.label, true)
    end)
end
-- Never rewrite the text while typing: preserve trailing dots and cursor.
local function parseDrop(text)
    text = text:gsub(",", ".")
    if not text:match("^%d*%.?%d*$") then return nil end
    return tonumber(text)
end
local lastValidDropText = tostring(state.drop)
track(dropBox:GetPropertyChangedSignal("Text"):Connect(function()
    if filteringDrop then return end
    local value = parseDrop(dropBox.Text)
    if value then
        lastValidDropText = dropBox.Text:gsub(",", ".")
        updateDrop(value)
    end
end))
track(dropBox.FocusLost:Connect(function()
    local value = parseDrop(dropBox.Text)
    local text = dropBox.Text:gsub(",", ".")
    if not value then
        text = lastValidDropText
        value = parseDrop(text) or state.drop
    end
    if value > MAX_DROP then text = tostring(MAX_DROP) end
    filteringDrop = true
    dropBox.Text = text
    filteringDrop = false
    lastValidDropText = text
    updateDrop(value)
end))

-- Chop: how bumpy the grass is
local function refreshChopText()
	chopBtn.Text = "Chop: " .. CHOPS[state.chopIdx].name
end
refreshChopText()
track(chopBtn.Activated:Connect(function()
	state.chopIdx = state.chopIdx % #CHOPS + 1
	refreshChopText()
	if state.active and state.material ~= nil then
		announce = true
		dirty = true
		planTimer = 1
		setStatus(state.label .. ": reshaping...", C.warn)
	end
end))

-- ============================================================
-- SLIDER + WINDOW DRAG + COLLAPSE (mouse and touch)
-- ============================================================

local function setSlider(n)
	n = math.clamp(n, 0, 1)
	sliderFill.Size = UDim2.new(n, 0, 1, 0)
	knob.Position = UDim2.new(n, 0, 0.5, 0)
	local r = RMIN + n * (RMAX - RMIN)
	state.range = math.clamp(math.floor(r / 64 + 0.5) * 64, RMIN, RMAX)
	rangeVal.Text = tostring(state.range)
	dirty = true
end
setSlider((DEFAULT_RANGE - RMIN) / (RMAX - RMIN))

local function isPress(i)
	return i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch
end
local function isMove(i)
	return i.UserInputType == Enum.UserInputType.MouseMovement or i.UserInputType == Enum.UserInputType.Touch
end

local sliding = false
local function slideTo(x)
	local ap, as = sliderTrack.AbsolutePosition, sliderTrack.AbsoluteSize
	if as.X > 0 then
		setSlider((x - ap.X) / as.X)
	end
end
local function startSlide(i)
	if isPress(i) then
		sliding = true
		slideTo(i.Position.X)
	end
end
track(sliderHit.InputBegan:Connect(startSlide))
track(knob.InputBegan:Connect(startSlide))

local function viewport()
	local cam = workspace.CurrentCamera
	return cam and cam.ViewportSize or Vector2.new(1280, 720)
end

local function updateScale()
	local vp = viewport()
	local s = math.min(1, (vp.Y - 20) / fullH, (vp.X - 20) / W)
	uiScale.Scale = math.max(0.5, s)
end

-- keeps the window from being dragged off screen
local function clampToScreen()
	local vp = viewport()
	local ap, as = main.AbsolutePosition, main.AbsoluteSize
	local dx, dy = 0, 0
	if ap.X < 0 then dx = -ap.X elseif ap.X + as.X > vp.X then dx = vp.X - ap.X - as.X end
	if ap.Y < 0 then dy = -ap.Y elseif ap.Y + as.Y > vp.Y then dy = vp.Y - ap.Y - as.Y end
	if dx ~= 0 or dy ~= 0 then
		local sc = uiScale.Scale
		local pos = main.Position
		main.Position = UDim2.new(pos.X.Scale, pos.X.Offset + dx / sc, pos.Y.Scale, pos.Y.Offset + dy / sc)
	end
end

updateScale()
local cam0 = workspace.CurrentCamera
if cam0 then
	track(cam0:GetPropertyChangedSignal("ViewportSize"):Connect(function()
		updateScale()
		task.defer(clampToScreen)
	end))
end

local dStart, dPos
track(titleBar.InputBegan:Connect(function(i)
	if isPress(i) then
		dStart = i.Position
		dPos = main.Position
	end
end))

track(UIS.InputChanged:Connect(function(i)
	if not isMove(i) then return end
	if sliding then
		slideTo(i.Position.X)
	elseif dStart then
		local d = (i.Position - dStart) / uiScale.Scale
		main.Position = UDim2.new(dPos.X.Scale, dPos.X.Offset + d.X, dPos.Y.Scale, dPos.Y.Offset + d.Y)
	end
end))

track(UIS.InputEnded:Connect(function(i)
	if not isPress(i) then return end
	sliding = false
	if dStart then
		dStart = nil
		clampToScreen()
	end
end))

local collapsed = false
track(colBtn.Activated:Connect(function()
	collapsed = not collapsed
	content.Visible = not collapsed
	colBtn.Text = collapsed and "+" or "-"
	main.Size = UDim2.new(0, W, 0, collapsed and TH or fullH)
end))

-- X: tap once to arm, tap again to unload everything this script made
local closeArmed = false
track(closeBtn.Activated:Connect(function()
	if not closeArmed then
		closeArmed = true
		closeBtn.Text = "?"
		local prevText, prevColor = statusLbl.Text, statusLbl.TextColor3
		setStatus("Tap X again to unload everything", C.warn)
		task.delay(2.5, function()
			if closeArmed and closeBtn.Parent then
				closeArmed = false
				closeBtn.Text = "X"
				if statusLbl.Text == "Tap X again to unload everything" then
					setStatus(prevText, prevColor)
				end
			end
		end)
		return
	end

 env.TerrainGUIUnload()
end))

env.TerrainGUIUnload = function()
 unloaded=true
 local _,restored=clearAll()
 if not restored then warn("[TerrainGUI] Some terrain could not be restored") end
 for _,c in ipairs(env.TerrainGUIConns or {}) do c:Disconnect() end
 env.TerrainGUIConns=nil; env.TerrainOrigTrans=nil; env.TerrainGUIUnload=nil
 grassFolder:Destroy(); sg:Destroy()
end

-- ============================================================
-- NEW BASEPLATES (streaming / respawned maps)
-- ============================================================

track(workspace.DescendantAdded:Connect(function(d)
	if not d:IsA("BasePart") then return end
	local s = d.Size
	if not (s.X > 100 or s.Z > 100 or nameLooksLikeFloor(d.Name)) then return end
	task.delay(0.3, function()
		if unloaded or plates[d] or not d.Parent then return end
		if not isBaseplate(d) then return end
		plates[d] = true
        if originalPlateColors[d] == nil then originalPlateColors[d] = d.Color end
		if state.cleared or not state.active then return end
		if not state.hadPlate then
			-- the game's real baseplate just loaded, so rebuild at its height
			computeGround()
			beginBuild(state.label, true)
        else
            applyPlateDrop(d)
            if state.material == nil or colorTarget == "Baseplates" or not state.needHide then
                pcall(hide, d)
            end
        end
	end)
end))

-- ============================================================
-- START
-- ============================================================

highlight(1)
pcall(scan)
computeGround()
beginBuild("Grass", true)
print("[TerrainGUI] Loaded")
