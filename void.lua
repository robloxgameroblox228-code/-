--[[
    VOID HvH | Roblox executor client
    Intended only for private HvH servers where client-side PvP tools are permitted.
    Keys: Q = Aim Lock, E = Spin, R = Auto Shoot, T = Speed, N = Noclip, RightShift = Menu
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local CoreGui = game:GetService("CoreGui")
local Workspace = game:GetService("Workspace")

local LocalPlayer = Players.LocalPlayer
local Camera = Workspace.CurrentCamera

local Config = { AimLock = false, AutoShoot = false, SpinBot = false, SpeedHack = false, NoClip = false, TeamCheck = true, WallCheck = true, AimSmooth = 0.32, AimFOV = 240, SpinSpeed = 1800, MoveSpeed = 120, FireDelay = 0.12 }
local State = { Target = nil, LastShot = 0, SpinAngle = 0, OldAutoRotate = nil, OldWalkSpeed = nil, OriginalCollisions = {} }

local function getCharacter(player)
    local character = player and player.Character
    if not character then return nil end
    local humanoid = character:FindFirstChildOfClass("Humanoid")
    local head = character:FindFirstChild("Head")
    local root = character:FindFirstChild("HumanoidRootPart")
    if not humanoid or humanoid.Health <= 0 or not head or not root then return nil end
    return character, humanoid, head, root
end

local function isEnemy(player)
    if player == LocalPlayer then return false end
    if Config.TeamCheck and LocalPlayer.Team ~= nil and player.Team ~= nil and LocalPlayer.Team == player.Team then return false end
    return true
end

local function hasLineOfSight(character, position)
    if not Config.WallCheck then return true end
    local params = RaycastParams.new()
    params.FilterType = Enum.RaycastFilterType.Exclude
    params.FilterDescendantsInstances = LocalPlayer.Character and { LocalPlayer.Character } or {}
    params.IgnoreWater = true
    local origin = Camera.CFrame.Position
    local result = Workspace:Raycast(origin, position - origin, params)
    return result ~= nil and result.Instance:IsDescendantOf(character)
end

local function findTarget()
    Camera = Workspace.CurrentCamera or Camera
    if not Camera then return nil end
    local viewport = Camera.ViewportSize
    local center = Vector2.new(viewport.X * 0.5, viewport.Y * 0.5)
    local bestPlayer, bestHead, bestDistance = nil, nil, Config.AimFOV
    for _, player in ipairs(Players:GetPlayers()) do
        if isEnemy(player) then
            local character, _, head = getCharacter(player)
            if character then
                local point, onScreen = Camera:WorldToViewportPoint(head.Position)
                if onScreen and point.Z > 0 then
                    local distance = (Vector2.new(point.X, point.Y) - center).Magnitude
                    if distance < bestDistance and hasLineOfSight(character, head.Position) then
                        bestDistance, bestPlayer, bestHead = distance, player, head
                    end
                end
            end
        end
    end
    return bestPlayer, bestHead
end

local guiParent
pcall(function() if typeof(gethui) == "function" then guiParent = gethui() end end)
if not guiParent then guiParent = CoreGui end

local ScreenGui = Instance.new("ScreenGui")
ScreenGui.Name = "VOID_HvH_Client"
ScreenGui.ResetOnSpawn = false
ScreenGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
local ok = pcall(function() ScreenGui.Parent = guiParent end)
if not ok then ScreenGui.Parent = LocalPlayer:WaitForChild("PlayerGui") end

local Panel = Instance.new("Frame")
Panel.Name = "Main"
Panel.Size = UDim2.fromOffset(292, 548)
Panel.Position = UDim2.new(0, 28, 0.5, -274)
Panel.BackgroundColor3 = Color3.fromRGB(12, 14, 20)
Panel.BorderSizePixel = 0
Panel.Parent = ScreenGui
Instance.new("UICorner", Panel).CornerRadius = UDim.new(0, 12)
local panelStroke = Instance.new("UIStroke", Panel)
panelStroke.Color = Color3.fromRGB(95, 105, 255)
panelStroke.Transparency = 0.22
panelStroke.Thickness = 1.3

local Top = Instance.new("Frame")
Top.Size = UDim2.new(1, 0, 0, 48)
Top.BackgroundColor3 = Color3.fromRGB(20, 23, 34)
Top.BorderSizePixel = 0
Top.Parent = Panel
Instance.new("UICorner", Top).CornerRadius = UDim.new(0, 12)

local Title = Instance.new("TextLabel")
Title.BackgroundTransparency = 1
Title.Position = UDim2.fromOffset(15, 5)
Title.Size = UDim2.new(1, -30, 0, 22)
Title.Font = Enum.Font.GothamBold
Title.Text = "VOID  /  HvH"
Title.TextColor3 = Color3.fromRGB(245, 246, 255)
Title.TextSize = 16
Title.TextXAlignment = Enum.TextXAlignment.Left
Title.Parent = Top

local Subtitle = Instance.new("TextLabel")
Subtitle.BackgroundTransparency = 1
Subtitle.Position = UDim2.fromOffset(15, 27)
Subtitle.Size = UDim2.new(1, -30, 0, 14)
Subtitle.Font = Enum.Font.Gotham
Subtitle.Text = "COMBAT CLIENT  •  PRIVATE SERVER"
Subtitle.TextColor3 = Color3.fromRGB(130, 140, 170)
Subtitle.TextSize = 9
Subtitle.TextXAlignment = Enum.TextXAlignment.Left
Subtitle.Parent = Top

local Status = Instance.new("TextLabel")
Status.BackgroundTransparency = 1
Status.Position = UDim2.fromOffset(15, 54)
Status.Size = UDim2.new(1, -30, 0, 22)
Status.Font = Enum.Font.GothamMedium
Status.Text = "TARGET: NONE"
Status.TextColor3 = Color3.fromRGB(150, 160, 185)
Status.TextSize = 11
Status.TextXAlignment = Enum.TextXAlignment.Left
Status.Parent = Panel

local function makeButton(text, y, height)
    local button = Instance.new("TextButton")
    button.Size = UDim2.new(1, -28, 0, height or 34)
    button.Position = UDim2.fromOffset(14, y)
    button.BackgroundColor3 = Color3.fromRGB(25, 29, 42)
    button.BorderSizePixel = 0
    button.AutoButtonColor = true
    button.Font = Enum.Font.GothamSemibold
    button.TextSize = 11
    button.TextColor3 = Color3.fromRGB(225, 230, 245)
    button.Text = text
    button.Parent = Panel
    Instance.new("UICorner", button).CornerRadius = UDim.new(0, 7)
    local stroke = Instance.new("UIStroke", button)
    stroke.Color = Color3.fromRGB(65, 75, 110)
    stroke.Transparency = 0.55
    return button
end

local function toggleButton(label, y, getter, setter)
    local button = makeButton("", y, 34)
    local function refresh()
        local enabled = getter()
        button.Text = label .. "   [" .. (enabled and "ON" or "OFF") .. "]"
        button.TextColor3 = enabled and Color3.fromRGB(130, 235, 180) or Color3.fromRGB(220, 225, 240)
        button.BackgroundColor3 = enabled and Color3.fromRGB(23, 48, 42) or Color3.fromRGB(25, 29, 42)
    end
    button.MouseButton1Click:Connect(function() setter(not getter()); refresh() end)
    refresh()
    return refresh
end

local function makeSlider(label, y, minValue, maxValue, getter, setter)
    local holder = Instance.new("Frame")
    holder.BackgroundTransparency = 1
    holder.Position = UDim2.fromOffset(14, y)
    holder.Size = UDim2.new(1, -28, 0, 42)
    holder.Parent = Panel
    local name = Instance.new("TextLabel")
    name.BackgroundTransparency = 1
    name.Size = UDim2.new(1, 0, 0, 17)
    name.Font = Enum.Font.GothamMedium
    name.TextSize = 10
    name.TextColor3 = Color3.fromRGB(190, 198, 220)
    name.TextXAlignment = Enum.TextXAlignment.Left
    name.Parent = holder
    local track = Instance.new("TextButton")
    track.Text = ""
    track.AutoButtonColor = false
    track.Position = UDim2.fromOffset(0, 23)
    track.Size = UDim2.new(1, 0, 0, 8)
    track.BackgroundColor3 = Color3.fromRGB(37, 42, 59)
    track.BorderSizePixel = 0
    track.Parent = holder
    Instance.new("UICorner", track).CornerRadius = UDim.new(1, 0)
    local fill = Instance.new("Frame")
    fill.BackgroundColor3 = Color3.fromRGB(105, 115, 255)
    fill.BorderSizePixel = 0
    fill.Parent = track
    Instance.new("UICorner", fill).CornerRadius = UDim.new(1, 0)
    local dragging = false
    local function updateFromX(x)
        local width = math.max(track.AbsoluteSize.X, 1)
        local alpha = math.clamp((x - track.AbsolutePosition.X) / width, 0, 1)
        setter(math.floor(minValue + (maxValue - minValue) * alpha + 0.5))
    end
    local function refresh()
        local value = getter()
        local alpha = math.clamp((value - minValue) / (maxValue - minValue), 0, 1)
        fill.Size = UDim2.new(alpha, 0, 1, 0)
        name.Text = label .. "  " .. tostring(value)
    end
    track.InputBegan:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
            dragging = true; updateFromX(input.Position.X); refresh()
        end
    end)
    UserInputService.InputChanged:Connect(function(input)
        if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
            updateFromX(input.Position.X); refresh()
        end
    end)
    UserInputService.InputEnded:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then dragging = false end
    end)
    refresh()
    return refresh
end

local setSpin, setSpeed, setNoClip
local refreshers = {}
refreshers[#refreshers + 1] = toggleButton("AIM LOCK      [Q]", 82, function() return Config.AimLock end, function(v) Config.AimLock = v end)
refreshers[#refreshers + 1] = toggleButton("AUTO SHOOT    [R]", 122, function() return Config.AutoShoot end, function(v) Config.AutoShoot = v end)
refreshers[#refreshers + 1] = toggleButton("SPINBOT       [E]", 162, function() return Config.SpinBot end, function(v) setSpin(v) end)
refreshers[#refreshers + 1] = toggleButton("TEAM CHECK", 202, function() return Config.TeamCheck end, function(v) Config.TeamCheck = v end)
refreshers[#refreshers + 1] = toggleButton("WALL CHECK", 242, function() return Config.WallCheck end, function(v) Config.WallCheck = v end)
refreshers[#refreshers + 1] = toggleButton("SPEEDHACK     [T]", 282, function() return Config.SpeedHack end, function(v) setSpeed(v) end)
refreshers[#refreshers + 1] = toggleButton("NOCLIP        [N]", 322, function() return Config.NoClip end, function(v) setNoClip(v) end)
refreshers[#refreshers + 1] = makeSlider("WALKSPEED", 366, 16, 300, function() return Config.MoveSpeed end, function(v) Config.MoveSpeed = v; if Config.SpeedHack then local _, h = getCharacter(LocalPlayer); if h then h.WalkSpeed = v end end end)
refreshers[#refreshers + 1] = makeSlider("AIM FOV", 412, 60, 500, function() return Config.AimFOV end, function(v) Config.AimFOV = v end)
refreshers[#refreshers + 1] = makeSlider("SPIN SPEED", 458, 360, 3600, function() return Config.SpinSpeed end, function(v) Config.SpinSpeed = v end)

local renderConnection
local unload = makeButton("UNLOAD / REMOVE", 506, 28)
unload.BackgroundColor3 = Color3.fromRGB(54, 27, 35)
unload.MouseButton1Click:Connect(function()
    if renderConnection then renderConnection:Disconnect() end
    setNoClip(false)
    setSpeed(false)
    local _, humanoid = getCharacter(LocalPlayer)
    if humanoid and State.OldAutoRotate ~= nil then humanoid.AutoRotate = State.OldAutoRotate end
    ScreenGui:Destroy()
end)
ScreenGui.Destroying:Connect(function()
    if renderConnection then renderConnection:Disconnect() end
    for part, oldValue in pairs(State.OriginalCollisions) do
        if part and part.Parent then part.CanCollide = oldValue end
    end
    State.OriginalCollisions = {}
    local _, humanoid = getCharacter(LocalPlayer)
    if humanoid and State.OldAutoRotate ~= nil then humanoid.AutoRotate = State.OldAutoRotate end
    if humanoid and State.OldWalkSpeed ~= nil then humanoid.WalkSpeed = State.OldWalkSpeed end
end)

local FOVCircle = Instance.new("Frame")
FOVCircle.Name = "FOV"
FOVCircle.BackgroundTransparency = 1
FOVCircle.AnchorPoint = Vector2.new(0.5, 0.5)
FOVCircle.Size = UDim2.fromOffset(Config.AimFOV * 2, Config.AimFOV * 2)
FOVCircle.Parent = ScreenGui
Instance.new("UICorner", FOVCircle).CornerRadius = UDim.new(1, 0)
local fovStroke = Instance.new("UIStroke", FOVCircle)
fovStroke.Color = Color3.fromRGB(120, 130, 255)
fovStroke.Thickness = 1
fovStroke.Transparency = 0.28

-- Drag menu by the header.
do
    local dragging, dragStart, startPosition = false, nil, nil
    Top.InputBegan:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
            dragging = true; dragStart = input.Position; startPosition = Panel.Position
        end
    end)
    UserInputService.InputChanged:Connect(function(input)
        if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
            local delta = input.Position - dragStart
            Panel.Position = UDim2.new(startPosition.X.Scale, startPosition.X.Offset + delta.X, startPosition.Y.Scale, startPosition.Y.Offset + delta.Y)
        end
    end)
    UserInputService.InputEnded:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then dragging = false end
    end)
end

setSpin = function(enabled)
    Config.SpinBot = enabled
    local _, humanoid = getCharacter(LocalPlayer)
    if humanoid then
        if enabled then State.OldAutoRotate = humanoid.AutoRotate; humanoid.AutoRotate = false
        elseif State.OldAutoRotate ~= nil then humanoid.AutoRotate = State.OldAutoRotate; State.OldAutoRotate = nil end
    end
    for _, refresh in ipairs(refreshers) do pcall(refresh) end
end

setSpeed = function(enabled)
    Config.SpeedHack = enabled
    local _, humanoid = getCharacter(LocalPlayer)
    if humanoid then
        if enabled then
            if State.OldWalkSpeed == nil then State.OldWalkSpeed = humanoid.WalkSpeed end
            humanoid.WalkSpeed = Config.MoveSpeed
        elseif State.OldWalkSpeed ~= nil then
            humanoid.WalkSpeed = State.OldWalkSpeed
            State.OldWalkSpeed = nil
        end
    end
    for _, refresh in ipairs(refreshers) do pcall(refresh) end
end

setNoClip = function(enabled)
    Config.NoClip = enabled
    if not enabled then
        for part, oldValue in pairs(State.OriginalCollisions) do
            if part and part.Parent then part.CanCollide = oldValue end
            State.OriginalCollisions[part] = nil
        end
    else
        local character = LocalPlayer.Character
        if character then
            for _, part in ipairs(character:GetDescendants()) do
                if part:IsA("BasePart") then
                    if State.OriginalCollisions[part] == nil then
                        State.OriginalCollisions[part] = part.CanCollide
                    end
                    part.CanCollide = false
                end
            end
        end
    end
    for _, refresh in ipairs(refreshers) do pcall(refresh) end
end

LocalPlayer.CharacterAdded:Connect(function()
    task.wait(0.5)
    State.OldWalkSpeed = nil
    State.OriginalCollisions = {}
    if Config.SpinBot then setSpin(true) end
    if Config.SpeedHack then setSpeed(true) end
    if Config.NoClip then setNoClip(true) end
end)

UserInputService.InputBegan:Connect(function(input, processed)
    if processed then return end
    if input.KeyCode == Enum.KeyCode.RightShift then Panel.Visible = not Panel.Visible
    elseif input.KeyCode == Enum.KeyCode.Q then Config.AimLock = not Config.AimLock
    elseif input.KeyCode == Enum.KeyCode.E then setSpin(not Config.SpinBot)
    elseif input.KeyCode == Enum.KeyCode.R then Config.AutoShoot = not Config.AutoShoot
    elseif input.KeyCode == Enum.KeyCode.T then setSpeed(not Config.SpeedHack)
    elseif input.KeyCode == Enum.KeyCode.N then setNoClip(not Config.NoClip) end
    for _, refresh in ipairs(refreshers) do pcall(refresh) end
end)

local function clickFire()
    if typeof(mouse1click) == "function" then
        local ok = pcall(mouse1click)
        if ok then return end
    end
    local tool = LocalPlayer.Character and LocalPlayer.Character:FindFirstChildOfClass("Tool")
    if tool then
        local ok = pcall(function() tool:Activate() end)
        if ok then return end
    end
    local ok, vim = pcall(function() return game:GetService("VirtualInputManager") end)
    if ok and vim then
        pcall(function()
            vim:SendMouseButtonEvent(0, 0, 0, true, game, 0)
            task.wait(0.025)
            vim:SendMouseButtonEvent(0, 0, 0, false, game, 0)
        end)
    end
end

renderConnection = RunService.RenderStepped:Connect(function(dt)
    Camera = Workspace.CurrentCamera or Camera
    if not Camera then return end
    local viewport = Camera.ViewportSize
    FOVCircle.Position = UDim2.fromOffset(viewport.X * 0.5, viewport.Y * 0.5)
    FOVCircle.Size = UDim2.fromOffset(Config.AimFOV * 2, Config.AimFOV * 2)
    FOVCircle.Visible = Config.AimLock or Config.AutoShoot

    if Config.SpeedHack then
        local _, humanoid, _, root = getCharacter(LocalPlayer)
        if humanoid then
            if State.OldWalkSpeed == nil then State.OldWalkSpeed = humanoid.WalkSpeed end
            humanoid.WalkSpeed = Config.MoveSpeed
            if root and humanoid.MoveDirection.Magnitude > 0.01 then
                local direction = humanoid.MoveDirection.Unit
                local velocity = root.AssemblyLinearVelocity
                root.AssemblyLinearVelocity = Vector3.new(direction.X * Config.MoveSpeed, velocity.Y, direction.Z * Config.MoveSpeed)
            end
        end
    end

    if Config.NoClip then
        local character = LocalPlayer.Character
        if character then
            for _, part in ipairs(character:GetDescendants()) do
                if part:IsA("BasePart") then
                    if State.OriginalCollisions[part] == nil then
                        State.OriginalCollisions[part] = part.CanCollide
                    end
                    part.CanCollide = false
                end
            end
        end
    end

    if Config.SpinBot then
        local character, _, _, root = getCharacter(LocalPlayer)
        if character and root then
            State.SpinAngle = (State.SpinAngle + math.rad(Config.SpinSpeed) * dt) % (math.pi * 2)
            root.CFrame = CFrame.new(root.Position) * CFrame.Angles(0, State.SpinAngle, 0)
        end
    end

    if Config.AimLock or Config.AutoShoot then
        local targetPlayer, targetHead = findTarget()
        State.Target = targetPlayer
        if targetPlayer and targetHead then
            Status.Text = "TARGET: " .. string.upper(targetPlayer.Name)
            Status.TextColor3 = Color3.fromRGB(130, 235, 180)
            local desired = CFrame.lookAt(Camera.CFrame.Position, targetHead.Position)
            Camera.CFrame = Camera.CFrame:Lerp(desired, Config.AimSmooth)
            if Config.AutoShoot and os.clock() - State.LastShot >= Config.FireDelay then
                State.LastShot = os.clock()
                clickFire()
            end
        else
            Status.Text = "TARGET: NONE"
            Status.TextColor3 = Color3.fromRGB(150, 160, 185)
        end
    else
        State.Target = nil
        Status.Text = "TARGET: NONE  |  STANDBY"
        Status.TextColor3 = Color3.fromRGB(150, 160, 185)
    end
end)

print("[VOID HvH] Loaded | T Speed | N Noclip | WALKSPEED 16-300 | Q Aim | E Spin | R Auto Shoot | RightShift Menu")
