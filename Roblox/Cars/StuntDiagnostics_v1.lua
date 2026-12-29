-- StuntDiagnostics_v1.lua
-- Read-only vehicle inspection for the Hydraulics / Stunt controller.
-- Run while seated in the target car. The complete report is copied to clipboard
-- when the executor exposes setclipboard/toclipboard; otherwise a scrollable report UI is shown.

local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")
local player = Players.LocalPlayer

local function safeRead(object, property)
    local ok, value = pcall(function() return object[property] end)
    if ok then return value end
    return nil
end

local function number(value, decimals)
    if type(value) ~= "number" then return "n/a" end
    return string.format("%." .. tostring(decimals or 2) .. "f", value)
end

local function vector(value)
    if typeof(value) ~= "Vector3" then return "n/a" end
    return string.format("(%.3f, %.3f, %.3f)", value.X, value.Y, value.Z)
end

local function degreesFromCFrame(cf)
    if typeof(cf) ~= "CFrame" then return "n/a" end
    local x, y, z = cf:ToOrientation()
    return string.format("(pitch %.1f°, yaw %.1f°, roll %.1f°)",
        math.deg(x), math.deg(y), math.deg(z))
end

local function relativePosition(root, part)
    if not root or not part or not part:IsA("BasePart") then return "n/a" end
    local ok, localCF = pcall(function()
        return root.CFrame:ToObjectSpace(part.CFrame)
    end)
    if not ok then return "n/a" end
    return vector(localCF.Position) .. " " .. degreesFromCFrame(localCF)
end

local function partMass(part)
    local ok, mass = pcall(function() return part:GetMass() end)
    if ok then return number(mass, 3) end
    return "n/a"
end

local function getVehicle()
    local character = player.Character
    local humanoid = character and character:FindFirstChildOfClass("Humanoid")
    local seat = humanoid and humanoid.SeatPart
    if not seat then return nil, nil end
    return seat:FindFirstAncestorOfClass("Model") or seat, seat
end

local vehicle, seat
local deadline = os.clock() + 30
repeat
    vehicle, seat = getVehicle()
    if vehicle then break end
    task.wait(0.25)
until os.clock() >= deadline

local lines = {}
local function add(value)
    lines[#lines + 1] = tostring(value)
end

add("=== VEHICLE STUNT DIAGNOSTICS v1 ===")
add("Timestamp: " .. os.date("!%Y-%m-%d %H:%M:%S UTC"))
add("PlaceId: " .. tostring(game.PlaceId))
add("GameId: " .. tostring(game.GameId))
add("Gravity: " .. number(Workspace.Gravity, 2))
add("Player: " .. tostring(player.Name))
add("")

if not vehicle or not seat then
    add("STATUS: NO VEHICLE SEAT DETECTED")
    add("Sit in the driver seat and run the diagnostics again.")
else
    add("STATUS: VEHICLE FOUND")
    add("Vehicle: " .. vehicle:GetFullName())
    add("Vehicle class: " .. vehicle.ClassName)
    add("Driver seat: " .. seat:GetFullName())
    add("Seat class: " .. seat.ClassName)
    add("Seat Anchored: " .. tostring(safeRead(seat, "Anchored")))
    add("Seat CFrame: " .. tostring(seat.CFrame))
    add("")

    local body = vehicle:FindFirstChild("Body")
    local weight = body and body:FindFirstChild("#Weight")
    local root = nil

    if weight and weight:IsA("BasePart") and not weight.Anchored then
        root = weight.AssemblyRootPart or weight
    end
    if not root and seat:IsA("BasePart") then
        root = seat.AssemblyRootPart or seat
    end
    if not root and vehicle:IsA("Model") and vehicle.PrimaryPart then
        root = vehicle.PrimaryPart.AssemblyRootPart or vehicle.PrimaryPart
    end

    add("=== CHASSIS ROOT ===")
    if root then
        add("Root: " .. root:GetFullName())
        add("Root class: " .. root.ClassName)
        add("Root size: " .. vector(root.Size))
        add("Root position: " .. vector(root.Position))
        add("Root orientation: " .. degreesFromCFrame(root.CFrame))
        add("LookVector: " .. vector(root.CFrame.LookVector))
        add("RightVector: " .. vector(root.CFrame.RightVector))
        add("UpVector: " .. vector(root.CFrame.UpVector))
        add("AssemblyMass: " .. number(safeRead(root, "AssemblyMass"), 3))
        add("AssemblyCenterOfMass: " .. vector(safeRead(root, "AssemblyCenterOfMass")))
        add("AssemblyLinearVelocity: " .. vector(safeRead(root, "AssemblyLinearVelocity")))
        add("AssemblyAngularVelocity: " .. vector(safeRead(root, "AssemblyAngularVelocity")))
        add("Root Anchored: " .. tostring(root.Anchored))
    else
        add("Root: NOT FOUND")
    end
    add("")

    add("=== BODY STRUCTURE ===")
    if body then
        add("Body: " .. body:GetFullName() .. " [" .. body.ClassName .. "]")
        for _, child in ipairs(body:GetChildren()) do
            add("  " .. child.Name .. " [" .. child.ClassName .. "]")
        end
    else
        add("Body folder/model not found")
    end
    add("")

    add("=== WHEELS / SPRINGS ===")
    local wheels = vehicle:FindFirstChild("Wheels")
    if wheels then
        add("Wheels container: " .. wheels:GetFullName())
    else
        add("Wheels container: NOT FOUND")
    end

    local wheelNames = {"FL", "FR", "RL", "RR"}
    for _, wheelName in ipairs(wheelNames) do
        local wheel = wheels and wheels:FindFirstChild(wheelName)
        add("-- " .. wheelName .. " --")
        if not wheel then
            add("  wheel object: MISSING")
        else
            add("  wheel object: " .. wheel:GetFullName() .. " [" .. wheel.ClassName .. "]")
            local wheelPart = wheel:IsA("BasePart") and wheel or wheel:FindFirstChildWhichIsA("BasePart", true)
            if wheelPart then
                add("  main part: " .. wheelPart:GetFullName())
                add("  world pos: " .. vector(wheelPart.Position))
                add("  local pos: " .. relativePosition(root, wheelPart))
                add("  size: " .. vector(wheelPart.Size))
                add("  CanCollide/CanTouch: " .. tostring(wheelPart.CanCollide) .. "/" .. tostring(wheelPart.CanTouch))
            else
                add("  no BasePart found in wheel object")
            end

            local spring = wheel:FindFirstChild("Spring", true)
            if spring and spring:IsA("SpringConstraint") then
                add("  spring: " .. spring:GetFullName())
                add("  Enabled: " .. tostring(spring.Enabled))
                add("  FreeLength: " .. number(safeRead(spring, "FreeLength"), 4))
                add("  CurrentLength: " .. number(safeRead(spring, "CurrentLength"), 4))
                add("  Stiffness: " .. number(safeRead(spring, "Stiffness"), 3))
                add("  Damping: " .. number(safeRead(spring, "Damping"), 3))
                add("  LimitsEnabled: " .. tostring(safeRead(spring, "LimitsEnabled")))
                add("  MinLength/MaxLength: " ..
                    number(safeRead(spring, "MinLength"), 4) .. "/" ..
                    number(safeRead(spring, "MaxLength"), 4))
                local function describeSpringAttachment(index, attachment)
                    if attachment then
                        local parentPart = attachment.Parent
                        add("  Attachment" .. tostring(index) .. ": " ..
                            attachment:GetFullName() .. " local=" ..
                            vector(safeRead(attachment, "Position")) ..
                            " world=" .. vector(safeRead(attachment, "WorldPosition")) ..
                            " parent=" .. tostring(parentPart and parentPart:GetFullName()))
                    else
                        add("  Attachment" .. tostring(index) .. ": nil")
                    end
                end
                describeSpringAttachment(0, a0)
                describeSpringAttachment(1, a1)
            else
                add("  SpringConstraint named Spring: MISSING")
            end
        end
    end
    add("")

    add("=== ALL SPRING CONSTRAINTS ===")
    local springCount = 0
    for _, object in ipairs(vehicle:GetDescendants()) do
        if object:IsA("SpringConstraint") then
            springCount += 1
            local a0 = object.Attachment0
            local a1 = object.Attachment1
            add(string.format("[%d] %s | enabled=%s | free=%s | current=%s | k=%s | d=%s",
                springCount, object:GetFullName(), tostring(object.Enabled),
                number(safeRead(object, "FreeLength"), 3),
                number(safeRead(object, "CurrentLength"), 3),
                number(safeRead(object, "Stiffness"), 2),
                number(safeRead(object, "Damping"), 2)))
            add("    A0=" .. tostring(a0 and a0:GetFullName()) ..
                " A1=" .. tostring(a1 and a1:GetFullName()))
        end
    end
    add("SpringConstraint count: " .. tostring(springCount))
    add("")

    add("=== ATTACHMENTS ===")
    local attachmentCount = 0
    for _, object in ipairs(vehicle:GetDescendants()) do
        if object:IsA("Attachment") then
            attachmentCount += 1
            local parentPart = object.Parent
            add(string.format("[%d] %s | local=%s | world=%s | axis=%s | secondary=%s | parent=%s",
                attachmentCount,
                object:GetFullName(),
                vector(object.Position),
                vector(object.WorldPosition),
                vector(object.Axis),
                vector(object.SecondaryAxis),
                tostring(parentPart and parentPart:GetFullName())))
        end
    end
    add("Attachment count: " .. tostring(attachmentCount))
    add("")

    add("=== CONSTRAINTS / ACTUATORS ===")
    local wanted = {
        HingeConstraint = true,
        BallSocketConstraint = true,
        CylindricalConstraint = true,
        PrismaticConstraint = true,
        RodConstraint = true,
        RopeConstraint = true,
        WeldConstraint = true,
        AlignOrientation = true,
        AlignPosition = true,
        VectorForce = true,
        VectorTorque = true,
        Torque = true,
        AngularVelocity = true,
        LinearVelocity = true,
        BodyAngularVelocity = true,
        BodyVelocity = true,
    }
    local constraintCount = 0
    for _, object in ipairs(vehicle:GetDescendants()) do
        if wanted[object.ClassName] then
            constraintCount += 1
            local a0 = safeRead(object, "Attachment0")
            local a1 = safeRead(object, "Attachment1")
            local line = string.format("[%d] %s [%s]", constraintCount, object:GetFullName(), object.ClassName)
            if a0 ~= nil or a1 ~= nil then
                line ..= " A0=" .. tostring(a0 and a0:GetFullName()) ..
                    " A1=" .. tostring(a1 and a1:GetFullName())
            end
            local enabled = safeRead(object, "Enabled")
            if enabled ~= nil then line ..= " Enabled=" .. tostring(enabled) end
            add(line)
        end
    end
    add("Constraint/actuator count: " .. tostring(constraintCount))
    add("")

    add("=== PARTS (LOCAL TO CHASSIS ROOT) ===")
    local parts = {}
    for _, object in ipairs(vehicle:GetDescendants()) do
        if object:IsA("BasePart") then
            parts[#parts + 1] = object
        end
    end
    table.sort(parts, function(a, b) return a:GetFullName() < b:GetFullName() end)
    add("BasePart count: " .. tostring(#parts))
    for index, part in ipairs(parts) do
        add(string.format("[%d] %s [%s] | size=%s | local=%s | mass=%s | anchored=%s | collide=%s",
            index, part:GetFullName(), part.ClassName,
            vector(part.Size), relativePosition(root, part),
            partMass(part),
            tostring(part.Anchored), tostring(part.CanCollide)))
    end
    add("")

    add("=== GROUND CONTACT RAYCASTS ===")
    if root and wheels then
        local params = RaycastParams.new()
        params.FilterType = Enum.RaycastFilterType.Exclude
        params.FilterDescendantsInstances = {vehicle, player.Character}
        params.IgnoreWater = false

        for _, wheelName in ipairs(wheelNames) do
            local wheel = wheels:FindFirstChild(wheelName)
            local part = wheel and (wheel:IsA("BasePart") and wheel or wheel:FindFirstChildWhichIsA("BasePart", true))
            if part then
                local result = Workspace:Raycast(part.Position, Vector3.new(0, -18, 0), params)
                if result then
                    add(string.format("%s: HIT %s | material=%s | distance=%.3f | normal=%s",
                        wheelName, result.Instance:GetFullName(), tostring(result.Material),
                        (part.Position - result.Position).Magnitude, vector(result.Normal)))
                else
                    add(wheelName .. ": no hit within 18 studs")
                end
            else
                add(wheelName .. ": wheel part unavailable")
            end
        end
    else
        add("Raycasts skipped: chassis root or Wheels container missing")
    end

    add("")
    add("=== END OF REPORT ===")
end

local report = table.concat(lines, "\n")
local copied = false
local copyError = nil

if type(setclipboard) == "function" then
    local ok, err = pcall(setclipboard, report)
    copied = ok
    copyError = err
elseif type(toclipboard) == "function" then
    local ok, err = pcall(toclipboard, report)
    copied = ok
    copyError = err
end

if copied then
    warn("[StuntDiagnostics] Full report copied to clipboard (" .. tostring(#report) .. " characters). Paste it into ChatGPT.")
else
    warn("[StuntDiagnostics] Clipboard function unavailable; showing the full report in a copyable window. Error: " .. tostring(copyError))
    local gui = Instance.new("ScreenGui")
    gui.Name = "StuntDiagnosticsReport"
    gui.ResetOnSpawn = false
    gui.Parent = player:WaitForChild("PlayerGui")

    local frame = Instance.new("Frame")
    frame.Size = UDim2.new(0.8, 0, 0.8, 0)
    frame.Position = UDim2.new(0.1, 0, 0.1, 0)
    frame.BackgroundColor3 = Color3.fromRGB(20, 20, 20)
    frame.BorderSizePixel = 0
    frame.Parent = gui

    local close = Instance.new("TextButton")
    close.Size = UDim2.new(0, 70, 0, 28)
    close.Position = UDim2.new(1, -78, 0, 6)
    close.Text = "CLOSE"
    close.Parent = frame
    close.MouseButton1Click:Connect(function() gui:Destroy() end)

    local textBox = Instance.new("TextBox")
    textBox.Size = UDim2.new(1, -16, 1, -44)
    textBox.Position = UDim2.new(0, 8, 0, 38)
    textBox.BackgroundColor3 = Color3.fromRGB(12, 12, 12)
    textBox.TextColor3 = Color3.fromRGB(230, 230, 230)
    textBox.TextXAlignment = Enum.TextXAlignment.Left
    textBox.TextYAlignment = Enum.TextYAlignment.Top
    textBox.TextSize = 12
    textBox.Font = Enum.Font.Code
    textBox.TextWrapped = false
    textBox.ClearTextOnFocus = false
    textBox.MultiLine = true
    textBox.TextEditable = true
    textBox.Text = report
    textBox.Parent = frame
end

print("[StuntDiagnostics] Report characters: " .. tostring(#report))
