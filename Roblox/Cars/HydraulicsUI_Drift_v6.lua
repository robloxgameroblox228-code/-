-- HydraulicsUI_DRIFT_v6.lua
-- Recovered from the user's saved Oct 27 and Oct 29 source versions.
-- Target car: Workspace.Cars.negtryifg943 (A-Chassis 1.7.2).
-- Modes: hop, rear-to-front suspension hop, sway, adjustable lean, ride-height adjustment, and drift/launch assist.
-- Run as a LocalScript in StarterPlayer > StarterPlayerScripts.
-- BodyVelocity / BodyAngularVelocity are intentionally retained for compatibility
-- with the original script and its behavior; Roblox now marks both classes deprecated.

local player = game.Players.LocalPlayer
local TweenService = game:GetService("TweenService")
local UIS = game:GetService("UserInputService")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

-- ==========================================
-- 0. ОЧИСТКА СТАРОГО
-- ==========================================
local HYDRAULICS_BUILD = "SL-2026.12.29.4.0-LIFT-HOP-ARMED-STUNTS"
local STOP_EVENT_NAME = "HydraulicsUI_Stop"
local pg = player:WaitForChild("PlayerGui")

-- Stop the previous copy before replacing its GUI. This also disconnects its physics loops.
local previousStopEvent = pg:FindFirstChild(STOP_EVENT_NAME)
if previousStopEvent and previousStopEvent:IsA("BindableEvent") then
    pcall(function() previousStopEvent:Fire() end)
    if previousStopEvent.Parent then previousStopEvent:Destroy() end
end

for _, name in ipairs({"HydraulicsUI", "AChassisTunerMenu", "RocketMenu", "TuneToggle"}) do
    local g = pg:FindFirstChild(name)
    if g then g:Destroy() end
end

local stopEvent = Instance.new("BindableEvent")
stopEvent.Name = STOP_EVENT_NAME
stopEvent.Parent = pg

-- ==========================================
-- 1. СОСТОЯНИЕ
-- ==========================================
local currentCar, hydraCar, swayCar, leanCar, driftCar = nil, nil, nil, nil, nil
local isHydraOn, isSwayOn, isLeanOn, isDriftOn = false, false, false, false
local hydraAttachment, hydraForce = nil, nil
local isDrift2On = false
local drift2Car, drift2Coroutine = nil, nil
local hydraCoroutine, swayCoroutine, leanCoroutine, driftCoroutine = nil, nil, nil, nil
local btnHydra, btnSway, btnLean, btnDrift, btnDrift2, btnWaveHop
local btnStuntOpen, btnBackflip, btnFrontflip, btnBarrelLeft, btnBarrelRight, btnYaw360, btnAirBrake
local toggleStuntPanel
local isStuntOn, isAirBrakeOn = false, false
local stuntCar, stuntCoroutine, stuntMode = nil, nil, nil
local armedStuntCar, armedStuntMode, armedStuntAxis, armedStuntDirection = nil, nil, nil, nil
local stuntAttachment, stuntTorque = nil, nil
local airBrakeCar, airBrakeAttachment, airBrakeTorque = nil, nil, nil
local isStuntPanelOpen = false
local leanTuneData, originalLeanSpeedLimit = nil, nil

local waveHopCar, waveHopCoroutine = nil, nil
local isWaveHopOn = false
local suspensionCar = nil
local suspensionSprings = {}
local suspensionAxles = {rear = {}, front = {}}
local suspensionOriginalLengths = {}
local suspensionOriginalPhysics = {}
local suspensionPulses = {}
local selectedSuspensionOffset = 0
local selectedStiffnessScale, selectedDampingScale = 1.0, 1.0
local updateSuspensionUI
local updateSuspensionLabUI

-- ==========================================
-- 2. НАСТРОЙКИ (мягкость/амплитуда)
-- ==========================================
local SWAY = {
    AMPLITUDE_DEG = 12,   -- амплитуда покачивания (градусы)
    OMEGA         = 2.1,  -- скорость, rad/s (немного быстрее)
    KP            = 2.5,  -- коэффициент P-регулятора
    FF            = 0.85, -- feedforward (0..1) — компенсация фазового запаздывания
    MAX_RATE      = 1.2,  -- макс. угловая скорость рад/с
    RAMP_TIME     = 0.7,  -- плавный вход в покачивание (сек)
}

local LEAN = {
    ANGLE_DEG = 30, -- default slider value
    KP        = 3.0,
    MAX_RATE  = 1.8, -- angular rotation rate, not road speed
    RAMP_TIME = 0.9,
}
local selectedLeanAngle = LEAN.ANGLE_DEG

local WAVE_HOP = {
    LIFT = 0.24,
    PULSE_TIME = 0.16,
    PAUSE_TIME = 0.10,
    CYCLE_TIME = 0.32,
}

-- Repeatable hydraulic lift pulse. The actuator compensates gravity and adds
-- a short, smooth upward acceleration so the chassis actually leaves the ground.
local HYDRA_HOP = {
    GROUND_RAY_LENGTH = 1.55,
    MIN_GROUNDED_WHEELS = 2,
    SETTLE_SPEED = 3.2,
    COOLDOWN = 1.05,
    RAMP_TIME = 0.07,
    HOLD_TIME = 0.12,
    RELEASE_TIME = 0.07,
    LIFT_ACCEL = 65,
}

local SUSPENSION = {
    -- Wider ride-height range: negative lowers, positive raises, zero restores stock.
    MIN_OFFSET = -0.75,
    MAX_OFFSET = 0.75,
    STEP = 0.05,
}

local SUSPENSION_TUNING = {
    MIN_SCALE = 0.25,       -- 25% of stock
    MAX_SCALE = 2.00,       -- 200% of stock
    STEP = 0.05,            -- 5% increments
    DRIFT2_STIFFNESS = 0.30,
    DRIFT2_DAMPING = 0.45,
}

-- Air stunts are torque-controlled and only engage after all four wheels lose ground contact.
-- Values are based on the measured 34.52 assembly mass and 6.479 x 4.286 x 16.679 chassis.
local STUNT = {
    GROUND_RAY_LENGTH = 1.20,
    MIN_AIR_SPEED = 8,
    MAX_ANGULAR_RATE = 3.2,
    MAX_ANGULAR_ACCEL = 4.8,
    RESPONSE = 4.5,
    MAX_DURATION = 7.0,
    AIR_BRAKE_GAIN = 4.5,
    AIR_BRAKE_MAX_ACCEL = 4.0,
}

-- Drift tuning. Suspension remains completely stock; only steering assist and launch boost are added.
local DRIFT = {
    BOOST_ACCEL    = 28,   -- unchanged forward launch assist
    YAW_RATE       = 0.78, -- stronger but still bounded steering assist
    YAW_FULL_SPEED = 18,   -- full steering assist at a moderate road speed
    LOW_SPEED_RATE = 0.82, -- retain strong response when moving slowly
    STEER_RESPONSE = 10,   -- smooth input changes to avoid sudden yaw snaps
    UPDATE_RATE    = 0.03,
}


-- ==========================================
-- 3. ХЕЛПЕРЫ
-- ==========================================
local function safeCancel(co)
    if co and coroutine.status(co) ~= "dead" then pcall(task.cancel, co) end
end

local function cleanTune(car, tag)
    if not car then return end
    for _, obj in pairs(car:GetDescendants()) do
        if obj.Name == tag then pcall(function() obj:Destroy() end) end
    end
end

local function getVehicle()
    local char = player.Character
    if not char then return nil end
    local hum = char:FindFirstChildOfClass("Humanoid")
    if not hum or not hum.SeatPart then return nil end
    return hum.SeatPart:FindFirstAncestorOfClass("Model") or hum.SeatPart
end

local function getGroundedWheelCount(car, rayLength)
    if not car then return 0 end
    local wheels = car:FindFirstChild("Wheels")
    if not wheels then return 0 end

    local params = RaycastParams.new()
    params.FilterType = Enum.RaycastFilterType.Exclude
    local excluded = {car}
    if player.Character then table.insert(excluded, player.Character) end
    params.FilterDescendantsInstances = excluded
    params.IgnoreWater = false

    local grounded = 0
    for _, wheelName in ipairs({"FL", "FR", "RL", "RR"}) do
        local wheel = wheels:FindFirstChild(wheelName)
        local wheelPart = wheel and (
            wheel:IsA("BasePart") and wheel or wheel:FindFirstChildWhichIsA("BasePart", true)
        )
        if wheelPart then
            local hit = Workspace:Raycast(
                wheelPart.Position,
                Vector3.new(0, -rayLength, 0),
                params
            )
            if hit and hit.Normal.Y > 0.35 then
                grounded += 1
            end
        end
    end
    return grounded
end

local function smooth01(value)
    local x = math.clamp(value, 0, 1)
    return x * x * (3 - 2 * x)
end

local function restoreSuspensionState()
    for spring, settings in pairs(suspensionOriginalPhysics) do
        if spring and spring.Parent then
            pcall(function()
                spring.Stiffness = settings.Stiffness
                spring.Damping = settings.Damping
            end)
        end
    end
    for spring, originalLength in pairs(suspensionOriginalLengths) do
        if spring and spring.Parent then
            pcall(function() spring.FreeLength = originalLength end)
        end
    end
    suspensionCar = nil
    table.clear(suspensionSprings)
    table.clear(suspensionAxles.rear)
    table.clear(suspensionAxles.front)
    table.clear(suspensionOriginalLengths)
    table.clear(suspensionOriginalPhysics)
    table.clear(suspensionPulses)
end

local function prepareSuspensionState(car)
    if not car then return false end
    if suspensionCar == car and #suspensionSprings == 4 then return true end
    restoreSuspensionState()

    local wheels = car:FindFirstChild("Wheels")
    if not wheels then return false end
    local mapping = {rear = {"RL", "RR"}, front = {"FL", "FR"}}

    for axleName, wheelNames in pairs(mapping) do
        for _, wheelName in ipairs(wheelNames) do
            local wheel = wheels:FindFirstChild(wheelName)
            local spring = wheel and wheel:FindFirstChild("Spring")
            if not spring or not spring:IsA("SpringConstraint") then
                restoreSuspensionState()
                return false
            end
            table.insert(suspensionSprings, spring)
            table.insert(suspensionAxles[axleName], spring)
            suspensionOriginalLengths[spring] = spring.FreeLength
            suspensionOriginalPhysics[spring] = {
                Stiffness = spring.Stiffness,
                Damping = spring.Damping
            }
            suspensionPulses[spring] = 0
        end
    end
    suspensionCar = car
    return #suspensionSprings == 4
end

local function applySuspensionSettings()
    if not suspensionCar then return end
    for _, spring in ipairs(suspensionSprings) do
        if spring and spring.Parent then
            local originalLength = suspensionOriginalLengths[spring]
            local pulse = suspensionPulses[spring] or 0
            if originalLength then
                pcall(function()
                    spring.FreeLength = math.max(0.1, originalLength + selectedSuspensionOffset + pulse)
                end)
            end
        end
    end
end

local function applySuspensionPhysics()
    -- Prepare the four springs on demand, so Lab sliders also work when ride height is at stock.
    if not suspensionCar then
        local activeCar = getVehicle()
        if activeCar and not prepareSuspensionState(activeCar) then
            warn("[HydraulicsUI] Suspension Lab: не удалось найти все 4 пружины.")
            return
        end
    end
    if not suspensionCar then return end

    for _, spring in ipairs(suspensionSprings) do
        local stock = suspensionOriginalPhysics[spring]
        if spring and spring.Parent and stock then
            local stiffness = stock.Stiffness * selectedStiffnessScale
            local damping = stock.Damping * selectedDampingScale

            if isDrift2On then
                stiffness = math.max(100, stiffness * SUSPENSION_TUNING.DRIFT2_STIFFNESS)
                damping = math.max(10, damping * SUSPENSION_TUNING.DRIFT2_DAMPING)
            end

            pcall(function()
                spring.Stiffness = math.max(1, stiffness)
                spring.Damping = math.max(0, damping)
            end)
        end
    end

    if updateSuspensionLabUI then updateSuspensionLabUI() end
end

local function setSuspensionTuning(kind, value)
    local step = SUSPENSION_TUNING.STEP
    local quantized = math.floor(value / step + 0.5) * step
    quantized = math.clamp(quantized, SUSPENSION_TUNING.MIN_SCALE, SUSPENSION_TUNING.MAX_SCALE)

    if kind == "stiffness" then
        selectedStiffnessScale = quantized
    elseif kind == "damping" then
        selectedDampingScale = quantized
    end

    applySuspensionPhysics()
    if updateSuspensionLabUI then updateSuspensionLabUI() end
end

local function applySuspensionPreset(stiffness, damping)
    selectedStiffnessScale = stiffness
    selectedDampingScale = damping
    applySuspensionPhysics()
    if updateSuspensionLabUI then updateSuspensionLabUI() end
end

local function setAxlePulse(axleName, amount)
    for _, spring in ipairs(suspensionAxles[axleName] or {}) do
        suspensionPulses[spring] = amount
    end
    applySuspensionSettings()
end

local function setSuspensionOffset(value)
    local step = SUSPENSION.STEP
    local quantized = math.floor(value / step + 0.5) * step
    selectedSuspensionOffset = math.clamp(quantized, SUSPENSION.MIN_OFFSET, SUSPENSION.MAX_OFFSET)

    local car = getVehicle()
    if car then
        if prepareSuspensionState(car) then
            applySuspensionSettings()
            applySuspensionPhysics()
        else
            warn("[HydraulicsUI] Не найдены все 4 пружины FL/FR/RL/RR.")
        end
    end
    if updateSuspensionUI then updateSuspensionUI() end
end

local function getChassis(car)
    if not car then return nil end

    if car:IsA("BasePart") then
        return car.AssemblyRootPart or car
    end

    if not car:IsA("Model") then return nil end

    -- The diagnostic dump identifies Body.#Weight as the main mass-carrying body part.
    -- Prefer its assembly root, then fall back to the driver's seat assembly.
    local body = car:FindFirstChild("Body")
    local weight = body and body:FindFirstChild("#Weight")
    if weight and weight:IsA("BasePart") and not weight.Anchored then
        local root = weight.AssemblyRootPart or weight
        local mass = 0
        pcall(function() mass = root.AssemblyMass end)
        if mass >= 10 then return root end
    end

    local seat = car:FindFirstChild("DriveSeat", true)
    if seat and seat:IsA("BasePart") then
        local root = seat.AssemblyRootPart or seat
        local mass = 0
        pcall(function() mass = root.AssemblyMass end)
        if mass >= 10 then return root end
    end

    if weight and weight:IsA("BasePart") then
        return weight.AssemblyRootPart or weight
    end

    if car.PrimaryPart then
        return car.PrimaryPart.AssemblyRootPart or car.PrimaryPart
    end

    -- Fallback for other compatible A-Chassis vehicles: prefer the heaviest physical part.
    local bestPart, bestMass = nil, -1
    for _, d in ipairs(car:GetDescendants()) do
        if d:IsA("BasePart") and d.Name ~= "DriveSeat" and d.Name ~= "VehicleSeat" then
            local mass = 0
            pcall(function() mass = d:GetMass() end)
            if mass > bestMass then
                bestPart, bestMass = d, mass
            end
        end
    end

    if bestPart then return bestPart.AssemblyRootPart or bestPart end
    return nil
end

local function getSafeMass(chassis)
    -- AssemblyMass reflects the complete rigid assembly, unlike the mass of a visual part.
    local mass = 0
    pcall(function() mass = chassis.AssemblyMass end)
    if not mass or mass < 10 then
        pcall(function() mass = chassis:GetMass() end)
    end
    if not mass or mass < 10 then mass = 100 end
    return mass
end

local function getApproxInertia(chassis)
    -- Box approximation around the measured chassis principal axes.
    -- X = pitch, Y = yaw, Z = barrel roll.
    local mass = getSafeMass(chassis)
    local size = chassis.Size
    local x, y, z = size.X, size.Y, size.Z
    return Vector3.new(
        math.max(mass * (y * y + z * z) / 12, 1),
        math.max(mass * (x * x + z * z) / 12, 1),
        math.max(mass * (x * x + y * y) / 12, 1)
    )
end

local function isVehicleAirborne(car)
    if not car then return false end
    local wheels = car:FindFirstChild("Wheels")
    if not wheels then return false end

    local params = RaycastParams.new()
    params.FilterType = Enum.RaycastFilterType.Exclude
    local excluded = {car}
    if player.Character then table.insert(excluded, player.Character) end
    params.FilterDescendantsInstances = excluded
    params.IgnoreWater = false

    for _, wheelName in ipairs({"FL", "FR", "RL", "RR"}) do
        local wheel = wheels:FindFirstChild(wheelName)
        local wheelPart = wheel and (
            wheel:IsA("BasePart") and wheel or wheel:FindFirstChildWhichIsA("BasePart", true)
        )
        if not wheelPart then return false end

        local hit = Workspace:Raycast(
            wheelPart.Position,
            Vector3.new(0, -STUNT.GROUND_RAY_LENGTH, 0),
            params
        )
        if hit and hit.Normal.Y > 0.35 then
            return false, wheelName
        end
    end

    return true
end

local function createTorqueActuator(chassis, prefix)
    local attachment = Instance.new("Attachment")
    attachment.Name = prefix .. "_Attachment"
    attachment.Parent = chassis

    local actuator = Instance.new("Torque")
    actuator.Name = prefix
    actuator.Attachment0 = attachment
    actuator.RelativeTo = Enum.ActuatorRelativeTo.World
    actuator.Torque = Vector3.zero
    actuator.Parent = chassis
    return attachment, actuator
end

local function destroyTorqueActuator(attachment, actuator)
    if actuator then pcall(function() actuator.Torque = Vector3.zero; actuator:Destroy() end) end
    if attachment then pcall(function() attachment:Destroy() end) end
end

local function getRoll(chassis)
    local cf = chassis.CFrame
    local look = cf.LookVector
    local flatLook = Vector3.new(look.X, 0, look.Z)
    local flatMagnitude = flatLook.Magnitude

    if flatMagnitude < 1e-4 then
        return math.asin(math.clamp(cf.RightVector.Y, -1, 1))
    end

    local referenceRight = flatLook.Unit:Cross(Vector3.new(0, 1, 0))
    local sinRoll = math.clamp(cf.RightVector.Y / flatMagnitude, -1, 1)
    local cosRoll = cf.RightVector:Dot(referenceRight)
    return math.atan2(sinRoll, cosRoll)
end

local function updateOneButton(button, label, enabled, activeColor, inactiveColor)
    if not button then return end
    button.Text = label .. (enabled and " • ВКЛ" or " • ВЫКЛ")
    button.BackgroundColor3 = enabled and activeColor or inactiveColor
    button.TextColor3 = enabled and Color3.fromRGB(0, 0, 0) or Color3.fromRGB(220, 220, 220)
end

local function updateButtons()
    updateOneButton(btnHydra, "🔽 ПОДПРЫГИВАНИЯ", isHydraOn,
        Color3.fromRGB(0, 200, 220), Color3.fromRGB(30, 30, 30))
    updateOneButton(btnSway, "↔️ ПОКАЧИВАНИЯ", isSwayOn,
        Color3.fromRGB(0, 200, 220), Color3.fromRGB(30, 30, 30))
    updateOneButton(btnLean, "↘️ ФИКС. НАКЛОН", isLeanOn,
        Color3.fromRGB(0, 200, 220), Color3.fromRGB(30, 30, 30))
    updateOneButton(btnDrift, "🏁 DRIFT MODE", isDriftOn,
        Color3.fromRGB(0, 200, 220), Color3.fromRGB(30, 30, 30))
    updateOneButton(btnDrift2, "🔥 DRIFT 2 • X4", isDrift2On,
        Color3.fromRGB(255, 110, 35), Color3.fromRGB(75, 35, 25))
    updateOneButton(btnWaveHop, "↗ ЗАД → ПЕРЕД", isWaveHopOn,
        Color3.fromRGB(0, 200, 220), Color3.fromRGB(30, 30, 30))
    local function updateStuntButton(button, label, mode)
        if not button then return end
        local active = isStuntOn and stuntMode == mode
        local armed = armedStuntMode == mode
        if armed then
            button.Text = label .. " • ОЖИДАНИЕ"
            button.BackgroundColor3 = Color3.fromRGB(255, 190, 80)
            button.TextColor3 = Color3.fromRGB(25, 20, 15)
        else
            updateOneButton(button, label, active,
                Color3.fromRGB(255, 170, 55), Color3.fromRGB(45, 37, 25))
        end
    end
    updateStuntButton(btnBackflip, "↶ BACKFLIP", "BACKFLIP")
    updateStuntButton(btnFrontflip, "↷ FRONTFLIP", "FRONTFLIP")
    updateStuntButton(btnBarrelLeft, "⟲ БОЧКА L", "BARREL LEFT")
    updateStuntButton(btnBarrelRight, "⟳ БОЧКА R", "BARREL RIGHT")
    updateStuntButton(btnYaw360, "↻ 360° YAW", "360 YAW")
    updateOneButton(btnAirBrake, "🛬 AIR BRAKE", isAirBrakeOn,
        Color3.fromRGB(0, 200, 220), Color3.fromRGB(30, 30, 30))
end

-- ==========================================
-- 4. ФИЗИКА
-- ==========================================
local function stopHydra()
    isHydraOn = false
    safeCancel(hydraCoroutine)
    hydraCoroutine = nil

    if hydraForce then
        pcall(function()
            hydraForce.Force = Vector3.zero
            hydraForce:Destroy()
        end)
    elseif hydraCar then
        cleanTune(hydraCar, "Tune_Hydra")
    end
    if hydraAttachment then
        pcall(function() hydraAttachment:Destroy() end)
    end

    hydraForce, hydraAttachment = nil, nil
    hydraCar = nil
    updateButtons()
end

local function stopSway()
    isSwayOn = false; safeCancel(swayCoroutine); swayCoroutine = nil
    if swayCar then cleanTune(swayCar, "Tune_Sway") end
    swayCar = nil; updateButtons()
end

local function restoreLeanSpeedLimit()
    if leanTuneData and originalLeanSpeedLimit ~= nil then
        pcall(function()
            leanTuneData.SpeedLimit = originalLeanSpeedLimit
        end)
    end
    leanTuneData = nil
    originalLeanSpeedLimit = nil
end

local function disableAChassisSpeedLimit(car)
    restoreLeanSpeedLimit()
    if not car then return false end

    local candidates = {}
    for _, obj in ipairs(car:GetDescendants()) do
        if obj:IsA("ModuleScript") then
            local n = string.lower(obj.Name)
            if n == "a-chassis tune" then
                table.insert(candidates, 1, obj)
            elseif string.find(n, "tune") then
                table.insert(candidates, obj)
            end
        end
    end

    for _, module in ipairs(candidates) do
        local ok, tune = pcall(require, module)
        if ok and type(tune) == "table" and type(tune.SpeedLimit) == "number" then
            leanTuneData = tune
            originalLeanSpeedLimit = tune.SpeedLimit
            tune.SpeedLimit = 0 -- In A-Chassis, 0 disables its km/h speed limiter.
            return true
        end
    end
    return false
end

local function stopLean()
    isLeanOn = false; safeCancel(leanCoroutine); leanCoroutine = nil
    if leanCar then cleanTune(leanCar, "Tune_Lean") end
    restoreLeanSpeedLimit()
    leanCar = nil; updateButtons()
end

local function stopDrift()
    isDriftOn = false
    safeCancel(driftCoroutine)
    driftCoroutine = nil
    if driftCar then
        cleanTune(driftCar, "Tune_Drift")
        cleanTune(driftCar, "Tune_Drift_Yaw")
        cleanTune(driftCar, "Tune_Drift_Attachment")
    end
    driftCar = nil
    updateButtons()
end

local function stopDrift2()
    isDrift2On = false
    safeCancel(drift2Coroutine)
    drift2Coroutine = nil
    if drift2Car then
        cleanTune(drift2Car, "Tune_Drift2")
        cleanTune(drift2Car, "Tune_Drift2_Yaw")
        cleanTune(drift2Car, "Tune_Drift2_Attachment")
    end
    drift2Car = nil
    applySuspensionPhysics()
    updateButtons()
end

-- 4.0.1 ПОСЛЕДОВАТЕЛЬНЫЙ ПРЫЖОК: ЗАДНЯЯ ОСЬ -> ПЕРЕДНЯЯ ОСЬ
local function stopWaveHop()
    isWaveHopOn = false
    safeCancel(waveHopCoroutine)
    waveHopCoroutine = nil
    for spring in pairs(suspensionPulses) do suspensionPulses[spring] = 0 end
    applySuspensionSettings()
    waveHopCar = nil
    updateButtons()
end

local function toggleWaveHop()
    local car = getVehicle()
    if not car then warn("[HydraulicsUI] Сначала сядь на водительское место."); return end
    if isWaveHopOn and waveHopCar ~= car then stopWaveHop() end
    if isWaveHopOn then stopWaveHop(); return end
    if not prepareSuspensionState(car) then
        warn("[HydraulicsUI] Не найдены пружины Wheels.RL/RR/FL/FR.Spring.")
        return
    end

    isWaveHopOn = true
    waveHopCar = car
    updateButtons()

    waveHopCoroutine = task.spawn(function()
        while isWaveHopOn do
            if getVehicle() ~= waveHopCar or suspensionCar ~= waveHopCar then break end
            setAxlePulse("rear", WAVE_HOP.LIFT)
            task.wait(WAVE_HOP.PULSE_TIME)
            if not isWaveHopOn then break end
            setAxlePulse("rear", 0)
            task.wait(WAVE_HOP.PAUSE_TIME)
            if not isWaveHopOn then break end
            setAxlePulse("front", WAVE_HOP.LIFT)
            task.wait(WAVE_HOP.PULSE_TIME)
            if not isWaveHopOn then break end
            setAxlePulse("front", 0)
            task.wait(WAVE_HOP.CYCLE_TIME)
        end
        for spring in pairs(suspensionPulses) do suspensionPulses[spring] = 0 end
        applySuspensionSettings()
        isWaveHopOn = false
        waveHopCar = nil
        waveHopCoroutine = nil
        updateButtons()
    end)
end

-- ==========================================
-- 4.0.2 STUNT LAB: torque-based air manoeuvres
-- ==========================================
local function stopAirBrake()
    isAirBrakeOn = false
    destroyTorqueActuator(airBrakeAttachment, airBrakeTorque)
    airBrakeAttachment, airBrakeTorque, airBrakeCar = nil, nil, nil
    updateButtons()
end

local function stopStunt(cancelThread)
    isStuntOn = false
    if cancelThread then safeCancel(stuntCoroutine) end
    destroyTorqueActuator(stuntAttachment, stuntTorque)
    stuntAttachment, stuntTorque = nil, nil
    stuntCar, stuntCoroutine, stuntMode = nil, nil, nil
    armedStuntCar, armedStuntMode, armedStuntAxis, armedStuntDirection = nil, nil, nil, nil
    updateButtons()
end

local function startAirStunt(name, axisName, direction)
    if isStuntOn then
        warn("[HydraulicsUI] Сначала дождись завершения текущего трюка.")
        return
    end

    local car = getVehicle()
    if not car then
        warn("[HydraulicsUI] Для трюка нужно сидеть за рулём.")
        return
    end

    local chassis = getChassis(car)
    if not chassis then
        warn("[HydraulicsUI] Не удалось определить основной корпус машины.")
        return
    end

    local airborne = isVehicleAirborne(car)
    if not airborne then
        warn("[HydraulicsUI] Трюк включается только в воздухе: сначала нужен настоящий отрыв всех 4 колёс.")
        return
    end

    local velocity = chassis.AssemblyLinearVelocity
    if velocity.Magnitude < STUNT.MIN_AIR_SPEED then
        warn("[HydraulicsUI] Недостаточная скорость для вращения. Нужен запас движения.")
        return
    end

    if isAirBrakeOn then stopAirBrake() end
    if isHydraOn then stopHydra() end
    if isSwayOn then stopSway() end
    if isLeanOn then stopLean() end
    if isDriftOn then stopDrift() end
    if isDrift2On then stopDrift2() end
    if isWaveHopOn then stopWaveHop() end

    local axisMap = {
        pitch = Vector3.new(1, 0, 0), -- nose-over-tail / tail-over-nose
        yaw = Vector3.new(0, 1, 0),   -- spin around vertical body axis
        roll = Vector3.new(0, 0, 1),  -- barrel roll around longitudinal body axis
    }
    local axisLocal = axisMap[axisName]
    if not axisLocal then
        warn("[HydraulicsUI] Неизвестная ось трюка.")
        return
    end
    axisLocal *= (direction >= 0 and 1 or -1)

    local inertia = getApproxInertia(chassis)
    local axisInertia = math.max(
        math.abs(axisLocal.X) * inertia.X
            + math.abs(axisLocal.Y) * inertia.Y
            + math.abs(axisLocal.Z) * inertia.Z,
        1
    )

    armedStuntCar, armedStuntMode, armedStuntAxis, armedStuntDirection = nil, nil, nil, nil
    stuntCar = car
    stuntMode = name
    isStuntOn = true
    stuntAttachment, stuntTorque = createTorqueActuator(chassis, "Tune_Stunt_Torque")
    updateButtons()

    local startTime = os.clock()
    local lastTime = startTime
    local travelledAngle = 0
    local settleTime = 0
    local totalAngle = math.pi * 2

    stuntCoroutine = task.spawn(function()
        while isStuntOn and os.clock() - startTime < STUNT.MAX_DURATION do
            if getVehicle() ~= stuntCar or not chassis.Parent then break end

            -- Abort powered rotation immediately when any wheel reconnects with the ground.
            if not isVehicleAirborne(stuntCar) and os.clock() - startTime > 0.12 then
                break
            end

            local now = os.clock()
            local dt = math.clamp(now - lastTime, 0, 0.05)
            lastTime = now

            local localAngularVelocity = chassis.CFrame:VectorToObjectSpace(
                chassis.AssemblyAngularVelocity
            )
            local currentRate = localAngularVelocity:Dot(axisLocal)
            local remaining = math.max(totalAngle - travelledAngle, 0)
            local targetRate = 0

            if remaining > 0.015 then
                -- Braking-distance profile: the controller slows before reaching one full turn.
                targetRate = math.min(
                    STUNT.MAX_ANGULAR_RATE,
                    math.sqrt(2 * STUNT.MAX_ANGULAR_ACCEL * remaining)
                )
            end

            local angularAcceleration = math.clamp(
                (targetRate - currentRate) * STUNT.RESPONSE,
                -STUNT.MAX_ANGULAR_ACCEL,
                STUNT.MAX_ANGULAR_ACCEL
            )

            local worldAxis = chassis.CFrame:VectorToWorldSpace(axisLocal)
            if stuntTorque and stuntTorque.Parent then
                stuntTorque.Torque = worldAxis * (axisInertia * angularAcceleration)
            else
                break
            end

            if remaining > 0.015 then
                travelledAngle += math.max(currentRate, 0) * dt
            elseif math.abs(currentRate) < 0.18 then
                settleTime += dt
                if settleTime >= 0.16 then break end
            else
                settleTime = 0
            end

            task.wait()
        end

        if stuntCoroutine == coroutine.running() then
            stopStunt(false)
        else
            destroyTorqueActuator(stuntAttachment, stuntTorque)
            stuntAttachment, stuntTorque = nil, nil
            stuntCar, stuntCoroutine, stuntMode = nil, nil, nil
            isStuntOn = false
            updateButtons()
        end
    end)
end

local function requestAirStunt(name, axisName, direction)
    if isStuntOn then
        warn("[HydraulicsUI] Сначала дождись завершения текущего трюка.")
        return
    end

    if armedStuntMode == name then
        armedStuntCar, armedStuntMode, armedStuntAxis, armedStuntDirection = nil, nil, nil, nil
        updateButtons()
        return
    end

    local car = getVehicle()
    if not car then
        warn("[HydraulicsUI] Для трюка нужно сидеть за рулём.")
        return
    end

    local chassis = getChassis(car)
    if not chassis then
        warn("[HydraulicsUI] Не удалось определить корпус машины.")
        return
    end

    local velocity = chassis.AssemblyLinearVelocity
    if isVehicleAirborne(car) and velocity.Magnitude >= STUNT.MIN_AIR_SPEED then
        startAirStunt(name, axisName, direction)
        return
    end

    armedStuntCar = car
    armedStuntMode = name
    armedStuntAxis = axisName
    armedStuntDirection = direction
    updateButtons()
    warn("[HydraulicsUI] Трюк выбран. Он запустится автоматически, когда все 4 колеса оторвутся от земли.")
end

local function toggleAirBrake()
    if isAirBrakeOn then
        stopAirBrake()
        return
    end

    local car = getVehicle()
    if not car then
        warn("[HydraulicsUI] Для AIR BRAKE нужно сидеть за рулём.")
        return
    end
    local chassis = getChassis(car)
    if not chassis then
        warn("[HydraulicsUI] Не удалось определить корпус машины.")
        return
    end
    if isStuntOn then stopStunt(true) end

    airBrakeCar = car
    airBrakeAttachment, airBrakeTorque = createTorqueActuator(chassis, "Tune_AirBrake")
    isAirBrakeOn = true
    updateButtons()
end

local function updateAirBrake()
    if not isAirBrakeOn or not airBrakeCar or not airBrakeTorque then return end
    if getVehicle() ~= airBrakeCar then
        stopAirBrake()
        return
    end

    local chassis = getChassis(airBrakeCar)
    if not chassis or not chassis.Parent or not isVehicleAirborne(airBrakeCar) then
        if airBrakeTorque.Parent then airBrakeTorque.Torque = Vector3.zero end
        return
    end

    local inertia = getApproxInertia(chassis)
    local localAngularVelocity = chassis.CFrame:VectorToObjectSpace(
        chassis.AssemblyAngularVelocity
    )
    local gain = STUNT.AIR_BRAKE_GAIN
    local maxAccel = STUNT.AIR_BRAKE_MAX_ACCEL
    local angularAcceleration = Vector3.new(
        math.clamp(-localAngularVelocity.X * gain, -maxAccel, maxAccel),
        math.clamp(-localAngularVelocity.Y * gain, -maxAccel, maxAccel),
        math.clamp(-localAngularVelocity.Z * gain, -maxAccel, maxAccel)
    )
    local localTorque = Vector3.new(
        inertia.X * angularAcceleration.X,
        inertia.Y * angularAcceleration.Y,
        inertia.Z * angularAcceleration.Z
    )
    airBrakeTorque.Torque = chassis.CFrame:VectorToWorldSpace(localTorque)
end

-- 4.1 ПОДПРЫГИВАНИЯ • NATURAL HYDRAULIC HOP
local function runNaturalHydraHop(chassis)
    local mass = getSafeMass(chassis)

    local attachment = Instance.new("Attachment")
    attachment.Name = "Tune_Hydra_Attachment"
    attachment.Parent = chassis
    hydraAttachment = attachment

    local preload = Instance.new("VectorForce")
    preload.Name = "Tune_Hydra"
    preload.Attachment0 = attachment
    preload.RelativeTo = Enum.ActuatorRelativeTo.World
    preload.ApplyAtCenterOfMass = true
    preload.Force = Vector3.zero
    preload.Parent = chassis
    hydraForce = preload

    local totalTime = HYDRA_HOP.RAMP_TIME + HYDRA_HOP.HOLD_TIME + HYDRA_HOP.RELEASE_TIME
    local startTime = os.clock()

    while isHydraOn and hydraCar and hydraForce == preload and preload.Parent do
        if getVehicle() ~= hydraCar or not chassis.Parent then break end

        local elapsed = os.clock() - startTime
        if elapsed >= totalTime then break end

        local envelope
        if elapsed < HYDRA_HOP.RAMP_TIME then
            envelope = smooth01(elapsed / HYDRA_HOP.RAMP_TIME)
        elseif elapsed < HYDRA_HOP.RAMP_TIME + HYDRA_HOP.HOLD_TIME then
            envelope = 1
        else
            local releaseElapsed = elapsed - HYDRA_HOP.RAMP_TIME - HYDRA_HOP.HOLD_TIME
            envelope = 1 - smooth01(releaseElapsed / HYDRA_HOP.RELEASE_TIME)
        end

        -- Compensate gravity while pulsing, then add a controlled upward acceleration.
        -- The smooth envelope avoids an abrupt velocity/CFrame snap.
        local upwardAcceleration = Workspace.Gravity + HYDRA_HOP.LIFT_ACCEL
        preload.Force = Vector3.new(0, mass * upwardAcceleration * envelope, 0)
        task.wait()
    end

    if preload and preload.Parent then
        preload.Force = Vector3.zero
        preload:Destroy()
    end
    if attachment and attachment.Parent then attachment:Destroy() end
    if hydraForce == preload then hydraForce = nil end
    if hydraAttachment == attachment then hydraAttachment = nil end
end

local function toggleHydra()
    local car = getVehicle()
    if not car then warn("[HydraulicsUI] Сначала сядь на водительское место."); return end
    local chassis = getChassis(car)
    if not chassis then warn("[HydraulicsUI] Не удалось определить основную сборку машины."); return end

    if isHydraOn and hydraCar ~= car then stopHydra() end
    if isHydraOn then stopHydra(); return end

    isHydraOn = true
    hydraCar = car
    updateButtons()

    hydraCoroutine = task.spawn(function()
        while isHydraOn do
            local activeCar = getVehicle()
            if not activeCar or activeCar ~= hydraCar then break end

            local currentChassis = getChassis(activeCar)
            if not currentChassis then break end

            local groundedWheels = getGroundedWheelCount(activeCar, HYDRA_HOP.GROUND_RAY_LENGTH)
            local verticalSpeed = math.abs(currentChassis.AssemblyLinearVelocity.Y)

            -- Only hop after the car has settled on at least three wheels.
            if groundedWheels >= HYDRA_HOP.MIN_GROUNDED_WHEELS
                and verticalSpeed <= HYDRA_HOP.SETTLE_SPEED
                and not hydraForce then
                runNaturalHydraHop(currentChassis)

                local cooldownStarted = os.clock()
                while isHydraOn and os.clock() - cooldownStarted < HYDRA_HOP.COOLDOWN do
                    if getVehicle() ~= hydraCar then break end
                    task.wait(0.04)
                end
            else
                task.wait(0.04)
            end
        end

        if hydraForce then
            pcall(function() hydraForce.Force = Vector3.zero; hydraForce:Destroy() end)
        end
        if hydraAttachment then
            pcall(function() hydraAttachment:Destroy() end)
        end
        hydraForce, hydraAttachment = nil, nil
        isHydraOn = false
        hydraCar = nil
        hydraCoroutine = nil
        updateButtons()
    end)
end

-- 4.2 ПОКАЧИВАНИЯ (симметричные, мягкие, с feedforward)
-- Физика: BodyAngularVelocity = LookVector * angVel
--         Положительный angVel → УМЕНЬШЕНИЕ roll → dφ/dt = -angVel
-- Значит для отслеживания φ*(t): angVel = -φ*'(t) + Kp*(φ - φ*)
local function toggleSway()
    local car = getVehicle()
    if not car then warn("[HydraulicsUI] Сначала сядь на водительское место."); return end
    local chassis = getChassis(car)
    if not chassis then warn("[HydraulicsUI] Не удалось определить основную сборку машины."); return end

    if isSwayOn and swayCar ~= car then stopSway() end
    if isSwayOn then stopSway(); return end
    if isLeanOn then stopLean() end

    isSwayOn = true; swayCar = car; updateButtons()

    local bav = Instance.new("BodyAngularVelocity")
    bav.Name = "Tune_Sway"
    local rollTorque = math.max(getSafeMass(chassis) * 1200, 12000)
    bav.MaxTorque = Vector3.new(rollTorque, 0, rollTorque)
    bav.Parent = chassis

    local AMPLITUDE = math.rad(SWAY.AMPLITUDE_DEG)
    local OMEGA     = SWAY.OMEGA
    local KP        = SWAY.KP
    local FF        = SWAY.FF
    local MAX_RATE  = SWAY.MAX_RATE
    local RAMP      = SWAY.RAMP_TIME

    local t0 = tick()
    swayCoroutine = task.spawn(function()
        while isSwayOn do
            local v = getVehicle(); if not v or v ~= swayCar or not bav.Parent then isSwayOn = false; break end
            local ch = getChassis(v); if not ch then isSwayOn = false; break end

            local t = tick() - t0
            -- Плавный вход амплитуды, чтобы не дёргало при включении
            local rampT = math.clamp(t / RAMP, 0, 1)
            local ramp = rampT * rampT * (3 - 2 * rampT)
            local A = AMPLITUDE * ramp

            -- Целевой угол и его производная
            local targetRoll = A * math.sin(t * OMEGA)
            local targetRate = A * OMEGA * math.cos(t * OMEGA)
            local currentRoll = getRoll(ch)

            -- Feedforward + P-регулятор с ПРАВИЛЬНЫМ знаком
            local angVel = -FF * targetRate + KP * (currentRoll - targetRoll)
            angVel = math.clamp(angVel, -MAX_RATE, MAX_RATE)

            bav.AngularVelocity = ch.CFrame.LookVector * angVel
            task.wait(0.03)
        end
        if bav and bav.Parent then bav:Destroy() end
        isSwayOn = false; swayCar = nil; updateButtons()
    end)
end

-- 4.3 ФИКСАЦИЯ НАКЛОНА (реальная, мягкая)
-- 4.4 DRIFT MODE
-- Stock suspension is left untouched. A bounded forward VectorForce improves launch
-- and a slightly stronger yaw assist makes steering response sharper.
local function toggleDrift()
    local car = getVehicle()
    if not car then warn("[HydraulicsUI] Сначала сядь на водительское место."); return end
    local chassis = getChassis(car)
    if not chassis then warn("[HydraulicsUI] Не удалось определить основную сборку машины."); return end

    if isDriftOn and driftCar ~= car then stopDrift() end
    if isDriftOn then stopDrift(); return end
    if isSwayOn then stopSway() end
    if isLeanOn then stopLean() end
    if isHydraOn then stopHydra() end
    if isDrift2On then stopDrift2() end

    local seat = player.Character and player.Character:FindFirstChildOfClass("Humanoid")
    seat = seat and seat.SeatPart
    if not seat or not seat:IsA("VehicleSeat") then
        warn("[HydraulicsUI] Не удалось получить VehicleSeat водителя.")
        return
    end

    isDriftOn = true
    driftCar = car
    updateButtons()

    local attachment = Instance.new("Attachment")
    attachment.Name = "Tune_Drift_Attachment"
    attachment.Parent = chassis

    local boost = Instance.new("VectorForce")
    boost.Name = "Tune_Drift"
    boost.Attachment0 = attachment
    boost.RelativeTo = Enum.ActuatorRelativeTo.World
    boost.ApplyAtCenterOfMass = true
    boost.Force = Vector3.zero
    boost.Parent = chassis

    local yaw = Instance.new("BodyAngularVelocity")
    yaw.Name = "Tune_Drift_Yaw"
    yaw.MaxTorque = Vector3.new(0, math.max(getSafeMass(chassis) * 2400, 50000), 0)
    yaw.AngularVelocity = Vector3.zero
    yaw.Parent = chassis

    local smoothedSteer = 0
    local lastUpdate = os.clock()

    driftCoroutine = task.spawn(function()
        while isDriftOn do
            local activeCar = getVehicle()
            if not activeCar or activeCar ~= driftCar or not chassis.Parent or not seat.Parent then
                break
            end

            local now = os.clock()
            local dt = math.clamp(now - lastUpdate, 0, 0.1)
            lastUpdate = now

            local targetSteer = math.clamp(seat.SteerFloat, -1, 1)
            if math.abs(targetSteer) < 0.025 then targetSteer = 0 end
            local blend = 1 - math.exp(-DRIFT.STEER_RESPONSE * dt)
            smoothedSteer += (targetSteer - smoothedSteer) * blend

            local throttle = math.clamp(seat.ThrottleFloat, 0, 1)
            local velocity = chassis.AssemblyLinearVelocity
            local horizontalSpeed = Vector3.new(velocity.X, 0, velocity.Z).Magnitude
            local mass = getSafeMass(chassis)

            -- Keep the launch boost horizontal even if the body is slightly pitched.
            local forward = Vector3.new(chassis.CFrame.LookVector.X, 0, chassis.CFrame.LookVector.Z)
            if forward.Magnitude > 1e-4 then
                boost.Force = forward.Unit * (mass * DRIFT.BOOST_ACCEL * throttle)
            else
                boost.Force = Vector3.zero
            end

            -- Strong assist from low speed, increasing smoothly with horizontal road speed.
            local speedFactor = math.clamp(horizontalSpeed / DRIFT.YAW_FULL_SPEED, 0, 1)
            local assist = DRIFT.LOW_SPEED_RATE + (1 - DRIFT.LOW_SPEED_RATE) * speedFactor
            yaw.AngularVelocity = Vector3.new(0, -smoothedSteer * DRIFT.YAW_RATE * assist, 0)

            task.wait(DRIFT.UPDATE_RATE)
        end

        if boost and boost.Parent then boost:Destroy() end
        if yaw and yaw.Parent then yaw:Destroy() end
        if attachment and attachment.Parent then attachment:Destroy() end
        isDriftOn = false
        driftCar = nil
        updateButtons()
    end)
end


-- 4.4.1 DRIFT MODE 2: doubled yaw assist + soft suspension
local function toggleDrift2()
    local car = getVehicle()
    if not car then warn("[HydraulicsUI] Сначала сядь на водительское место."); return end
    local chassis = getChassis(car)
    if not chassis then warn("[HydraulicsUI] Не удалось определить основную сборку машины."); return end

    if isDrift2On and drift2Car ~= car then stopDrift2() end
    if isDrift2On then stopDrift2(); return end
    if isSwayOn then stopSway() end
    if isLeanOn then stopLean() end
    if isHydraOn then stopHydra() end
    if isDriftOn then stopDrift() end

    local seat = player.Character and player.Character:FindFirstChildOfClass("Humanoid")
    seat = seat and seat.SeatPart
    if not seat or not seat:IsA("VehicleSeat") then
        warn("[HydraulicsUI] Не удалось получить VehicleSeat водителя.")
        return
    end

    if not prepareSuspensionState(car) then
        warn("[HydraulicsUI] Не найдены все 4 пружины; мягкая подвеска не включена.")
        return
    end
    isDrift2On = true
    drift2Car = car
    applySuspensionPhysics()
    updateButtons()

    local attachment = Instance.new("Attachment")
    attachment.Name = "Tune_Drift2_Attachment"
    attachment.Parent = chassis

    local boost = Instance.new("VectorForce")
    boost.Name = "Tune_Drift2"
    boost.Attachment0 = attachment
    boost.RelativeTo = Enum.ActuatorRelativeTo.World
    boost.ApplyAtCenterOfMass = true
    boost.Force = Vector3.zero
    boost.Parent = chassis

    local yaw = Instance.new("BodyAngularVelocity")
    yaw.Name = "Tune_Drift2_Yaw"
    yaw.MaxTorque = Vector3.new(0, math.max(getSafeMass(chassis) * 2400, 50000), 0)
    yaw.AngularVelocity = Vector3.zero
    yaw.Parent = chassis

    local smoothedSteer = 0
    local lastUpdate = os.clock()

    drift2Coroutine = task.spawn(function()
        while isDrift2On do
            local activeCar = getVehicle()
            if not activeCar or activeCar ~= drift2Car or not chassis.Parent or not seat.Parent then
                break
            end

            local now = os.clock()
            local dt = math.clamp(now - lastUpdate, 0, 0.1)
            lastUpdate = now

            local targetSteer = math.clamp(seat.SteerFloat, -1, 1)
            if math.abs(targetSteer) < 0.025 then targetSteer = 0 end
            local blend = 1 - math.exp(-DRIFT.STEER_RESPONSE * dt)
            smoothedSteer += (targetSteer - smoothedSteer) * blend

            local throttle = math.clamp(seat.ThrottleFloat, 0, 1)
            local velocity = chassis.AssemblyLinearVelocity
            local horizontalSpeed = Vector3.new(velocity.X, 0, velocity.Z).Magnitude
            local mass = getSafeMass(chassis)

            -- Keep the launch boost horizontal even if the body is slightly pitched.
            local forward = Vector3.new(chassis.CFrame.LookVector.X, 0, chassis.CFrame.LookVector.Z)
            if forward.Magnitude > 1e-4 then
                boost.Force = forward.Unit * (mass * DRIFT.BOOST_ACCEL * throttle)
            else
                boost.Force = Vector3.zero
            end

            -- Strong assist from low speed, increasing smoothly with horizontal road speed.
            local speedFactor = math.clamp(horizontalSpeed / DRIFT.YAW_FULL_SPEED, 0, 1)
            local assist = DRIFT.LOW_SPEED_RATE + (1 - DRIFT.LOW_SPEED_RATE) * speedFactor
            yaw.AngularVelocity = Vector3.new(0, -smoothedSteer * (DRIFT.YAW_RATE * 4) * assist, 0)

            task.wait(DRIFT.UPDATE_RATE)
        end

        if boost and boost.Parent then boost:Destroy() end
        if yaw and yaw.Parent then yaw:Destroy() end
        if attachment and attachment.Parent then attachment:Destroy() end
        isDrift2On = false
        drift2Car = nil
        updateButtons()
    end)
end

local function toggleLean()
    local car = getVehicle()
    if not car then warn("[HydraulicsUI] Сначала сядь на водительское место."); return end
    local chassis = getChassis(car)
    if not chassis then warn("[HydraulicsUI] Не удалось определить основную сборку машины."); return end

    if isLeanOn and leanCar ~= car then stopLean() end
    if isLeanOn then stopLean(); return end
    if isSwayOn then stopSway() end

    isLeanOn = true; leanCar = car
    local speedLimitRemoved = disableAChassisSpeedLimit(car)
    if not speedLimitRemoved then
        warn("[HydraulicsUI] Не удалось найти Tune.SpeedLimit; лимит A-Chassis не изменён.")
    end
    updateButtons()

    local bav = Instance.new("BodyAngularVelocity")
    bav.Name = "Tune_Lean"
    -- Restore the original roll-only torque so this mode does not add a new torque cap.
    bav.MaxTorque = Vector3.new(math.huge, 0, math.huge)
    bav.Parent = chassis

    -- Keep the chosen side; the slider changes the magnitude live.
    local targetDirection = (math.random(1, 2) == 1) and 1 or -1

    local KP        = LEAN.KP
    local MAX_RATE  = LEAN.MAX_RATE
    local RAMP      = LEAN.RAMP_TIME

    local t0 = tick()
    local recoveringFromOverTilt = false
    local leanLimit = math.rad(55)
    local recoveryRelease = math.rad(45)

    leanCoroutine = task.spawn(function()
        while isLeanOn do
            local v = getVehicle(); if not v or v ~= leanCar or not bav.Parent then isLeanOn = false; break end
            local ch = getChassis(v); if not ch then isLeanOn = false; break end

            local t = tick() - t0
            -- Smoothly ramp toward the requested lean angle.
            local rampT = math.clamp(t / RAMP, 0, 1)
            local ramp = rampT * rampT * (3 - 2 * rampT)
            local target = math.rad(selectedLeanAngle) * targetDirection * ramp
            local currentRoll = getRoll(ch)
            local absRoll = math.abs(currentRoll)

            -- Hysteresis: if roll reaches 40 degrees, stop leaning outward and recover toward level.
            -- Release recovery only after the body returns below 30 degrees.
            if absRoll >= leanLimit then
                recoveringFromOverTilt = true
            elseif absRoll <= recoveryRelease then
                recoveringFromOverTilt = false
            end

            local angVel
            if recoveringFromOverTilt then
                angVel = 4.5 * currentRoll
                angVel = math.clamp(angVel, -2.2, 2.2)
            else
                angVel = KP * (currentRoll - target)
                angVel = math.clamp(angVel, -MAX_RATE, MAX_RATE)
            end

            bav.AngularVelocity = ch.CFrame.LookVector * angVel
            task.wait(0.03)
        end
        if bav and bav.Parent then bav:Destroy() end
        isLeanOn = false; leanCar = nil; updateButtons()
    end)
end

-- ==========================================
-- 5. АВТО-СБРОС ПРИ СМЕНЕ МАШИНЫ
-- ==========================================
local heartbeatConnection = RunService.Heartbeat:Connect(function()
    local v = getVehicle()
    if v ~= currentCar then
        if isHydraOn then stopHydra() end
        if isSwayOn then stopSway() end
        if isLeanOn then stopLean() end
        if isDriftOn then stopDrift() end
        if isDrift2On then stopDrift2() end
        if isWaveHopOn then stopWaveHop() end
        if isStuntOn then stopStunt(true) end
        if isAirBrakeOn then stopAirBrake() end
        restoreSuspensionState()
        currentCar = v
        local hasCustomTuning = math.abs(selectedStiffnessScale - 1) > 0.001
            or math.abs(selectedDampingScale - 1) > 0.001
        if currentCar and (math.abs(selectedSuspensionOffset) > 0.001 or hasCustomTuning) then
            if prepareSuspensionState(currentCar) then
                applySuspensionSettings()
                applySuspensionPhysics()
            end
        end
    end
    if armedStuntMode then
        if not v or v ~= armedStuntCar then
            armedStuntCar, armedStuntMode, armedStuntAxis, armedStuntDirection = nil, nil, nil, nil
            updateButtons()
        else
            local armedChassis = getChassis(v)
            if armedChassis and isVehicleAirborne(v)
                and armedChassis.AssemblyLinearVelocity.Magnitude >= STUNT.MIN_AIR_SPEED then
                local mode, axis, direction = armedStuntMode, armedStuntAxis, armedStuntDirection
                armedStuntCar, armedStuntMode, armedStuntAxis, armedStuntDirection = nil, nil, nil, nil
                startAirStunt(mode, axis, direction)
            end
        end
    end
    if isAirBrakeOn then updateAirBrake() end
end)

-- ==========================================
-- 6. UI
-- ==========================================
local ScreenGui = Instance.new("ScreenGui")
ScreenGui.Name = "HydraulicsUI"
ScreenGui.ResetOnSpawn = false
ScreenGui:SetAttribute("BuildVersion", HYDRAULICS_BUILD)
ScreenGui.Parent = pg

local ToggleBtn = Instance.new("TextButton")
ToggleBtn.Size = UDim2.new(0, 35, 0, 35)
ToggleBtn.Position = UDim2.new(0, 20, 0.5, 0)
ToggleBtn.BackgroundColor3 = Color3.fromRGB(15, 15, 15)
ToggleBtn.Text = "⚙️"
ToggleBtn.TextSize = 16
ToggleBtn.TextColor3 = Color3.fromRGB(0, 255, 255)
ToggleBtn.Font = Enum.Font.GothamBold
ToggleBtn.BorderSizePixel = 0
ToggleBtn.Parent = ScreenGui
Instance.new("UICorner", ToggleBtn).CornerRadius = UDim.new(0, 8)

local MainFrame = Instance.new("Frame")
MainFrame.Size = UDim2.new(0, 0, 0, 0)
MainFrame.BackgroundColor3 = Color3.fromRGB(20, 20, 20)
MainFrame.BorderSizePixel = 0
MainFrame.ClipsDescendants = true
MainFrame.Parent = ScreenGui
Instance.new("UICorner", MainFrame).CornerRadius = UDim.new(0, 8)

local StuntFrame

local function syncMenuPosition()
    MainFrame.Position = UDim2.new(
        ToggleBtn.Position.X.Scale, ToggleBtn.Position.X.Offset + 42,
        ToggleBtn.Position.Y.Scale, ToggleBtn.Position.Y.Offset
    )
    if StuntFrame then
        StuntFrame.Position = UDim2.new(
            ToggleBtn.Position.X.Scale, ToggleBtn.Position.X.Offset + 230,
            ToggleBtn.Position.Y.Scale, ToggleBtn.Position.Y.Offset
        )
    end
end
syncMenuPosition()

local Title = Instance.new("TextLabel")
Title.Size = UDim2.new(1, 0, 0, 20)
Title.BackgroundTransparency = 1
Title.Text = "ГИДРАВЛИКА • LIFT HOP v3.2"
Title.TextColor3 = Color3.fromRGB(150, 150, 150)
Title.Font = Enum.Font.GothamBold
Title.TextSize = 10
Title.TextXAlignment = Enum.TextXAlignment.Center
Title.Parent = MainFrame

local function createBtn(text, yPos, onClick)
    local btn = Instance.new("TextButton")
    btn.Size = UDim2.new(1, -16, 0, 30)
    btn.Position = UDim2.new(0, 8, 0, yPos)
    btn.BackgroundColor3 = Color3.fromRGB(30, 30, 30)
    btn.Text = text
    btn.TextColor3 = Color3.fromRGB(220, 220, 220)
    btn.Font = Enum.Font.GothamBold
    btn.TextSize = 10
    btn.BorderSizePixel = 0
    btn.Parent = MainFrame
    Instance.new("UICorner", btn).CornerRadius = UDim.new(0, 6)

    btn.MouseEnter:Connect(function()
        local active = (btn == btnHydra and isHydraOn) or (btn == btnSway and isSwayOn)
            or (btn == btnLean and isLeanOn) or (btn == btnDrift and isDriftOn)
            or (btn == btnDrift2 and isDrift2On) or (btn == btnWaveHop and isWaveHopOn)
        if not active then TweenService:Create(btn, TweenInfo.new(0.15), {BackgroundColor3 = Color3.fromRGB(50, 50, 50)}):Play() end
    end)
    btn.MouseLeave:Connect(updateButtons)
    btn.MouseButton1Click:Connect(function() onClick(); updateButtons() end)
    return btn
end

btnHydra  = createBtn("🔽 ПОДПРЫГИВАНИЯ • ВЫКЛ", 25, toggleHydra)
btnSway   = createBtn("↔️ ПОКАЧИВАНИЯ • ВЫКЛ",   60, toggleSway)
btnLean   = createBtn("↘️ ФИКС. НАКЛОН • ВЫКЛ",  95, toggleLean)
btnDrift  = createBtn("🏁 DRIFT MODE • ВЫКЛ",    130, toggleDrift)
btnDrift2 = createBtn("🔥 DRIFT 2 • X4 • ВЫКЛ",  165, toggleDrift2)
btnWaveHop = createBtn("↗ ЗАД → ПЕРЕД • ВЫКЛ",   200, toggleWaveHop)
btnStuntOpen = createBtn("🤸 STUNT LAB", 445, function()
    if toggleStuntPanel then toggleStuntPanel() end
end)
updateButtons()

-- Live angle slider for FIX LEAN: 0..45 degrees.
local angleLabel = Instance.new("TextLabel")
angleLabel.Size = UDim2.new(1, -16, 0, 15)
angleLabel.Position = UDim2.new(0, 8, 0, 237)
angleLabel.BackgroundTransparency = 1
angleLabel.Font = Enum.Font.GothamBold
angleLabel.TextSize = 9
angleLabel.TextColor3 = Color3.fromRGB(220, 220, 220)
angleLabel.Text = "УГОЛ НАКЛОНА: " .. tostring(selectedLeanAngle) .. "°"
angleLabel.Parent = MainFrame

local angleTrack = Instance.new("TextButton")
angleTrack.Name = "LeanAngleSlider"
angleTrack.Size = UDim2.new(1, -24, 0, 8)
angleTrack.Position = UDim2.new(0, 12, 0, 259)
angleTrack.BackgroundColor3 = Color3.fromRGB(65, 65, 65)
angleTrack.BorderSizePixel = 0
angleTrack.Text = ""
angleTrack.AutoButtonColor = false
angleTrack.Parent = MainFrame
Instance.new("UICorner", angleTrack).CornerRadius = UDim.new(1, 0)

local angleFill = Instance.new("Frame")
angleFill.Size = UDim2.new(selectedLeanAngle / 45, 0, 1, 0)
angleFill.BackgroundColor3 = Color3.fromRGB(0, 200, 220)
angleFill.BorderSizePixel = 0
angleFill.Parent = angleTrack
Instance.new("UICorner", angleFill).CornerRadius = UDim.new(1, 0)

local angleKnob = Instance.new("TextButton")
angleKnob.Size = UDim2.new(0, 14, 0, 14)
angleKnob.AnchorPoint = Vector2.new(0.5, 0.5)
angleKnob.Position = UDim2.new(selectedLeanAngle / 45, 0, 0.5, 0)
angleKnob.BackgroundColor3 = Color3.fromRGB(245, 245, 245)
angleKnob.BorderSizePixel = 0
angleKnob.Text = ""
angleKnob.AutoButtonColor = false
angleKnob.Parent = angleTrack
Instance.new("UICorner", angleKnob).CornerRadius = UDim.new(1, 0)

local function setLeanAngle(value)
    selectedLeanAngle = math.clamp(math.floor(value + 0.5), 0, 45)
    angleLabel.Text = "УГОЛ НАКЛОНА: " .. tostring(selectedLeanAngle) .. "°"
    local alpha = selectedLeanAngle / 45
    angleFill.Size = UDim2.new(alpha, 0, 1, 0)
    angleKnob.Position = UDim2.new(alpha, 0, 0.5, 0)
end

local angleDragging = false
local function updateAngleFromX(x)
    local width = angleTrack.AbsoluteSize.X
    if width <= 0 then return end
    local alpha = math.clamp((x - angleTrack.AbsolutePosition.X) / width, 0, 1)
    setLeanAngle(alpha * 45)
end
local function beginAngleDrag(input)
    if input.UserInputType == Enum.UserInputType.MouseButton1
        or input.UserInputType == Enum.UserInputType.Touch then
        angleDragging = true
        updateAngleFromX(input.Position.X)
    end
end

local angleSliderConnections = {}
angleSliderConnections[#angleSliderConnections + 1] = angleTrack.InputBegan:Connect(beginAngleDrag)
angleSliderConnections[#angleSliderConnections + 1] = angleKnob.InputBegan:Connect(beginAngleDrag)
angleSliderConnections[#angleSliderConnections + 1] = UIS.InputChanged:Connect(function(input)
    if angleDragging and (input.UserInputType == Enum.UserInputType.MouseMovement
        or input.UserInputType == Enum.UserInputType.Touch) then
        updateAngleFromX(input.Position.X)
    end
end)
angleSliderConnections[#angleSliderConnections + 1] = UIS.InputEnded:Connect(function(input)
    if input.UserInputType == Enum.UserInputType.MouseButton1
        or input.UserInputType == Enum.UserInputType.Touch then
        angleDragging = false
    end
end)

-- Suspension height slider: negative lowers, positive raises; zero restores stock.
local suspensionLabel = Instance.new("TextLabel")
suspensionLabel.Size = UDim2.new(1, -16, 0, 15)
suspensionLabel.Position = UDim2.new(0, 8, 0, 283)
suspensionLabel.BackgroundTransparency = 1
suspensionLabel.Font = Enum.Font.GothamBold
suspensionLabel.TextSize = 8
suspensionLabel.TextColor3 = Color3.fromRGB(220, 220, 220)
suspensionLabel.Parent = MainFrame

local suspensionTrack = Instance.new("TextButton")
suspensionTrack.Name = "SuspensionHeightSlider"
suspensionTrack.Size = UDim2.new(1, -24, 0, 8)
suspensionTrack.Position = UDim2.new(0, 12, 0, 308)
suspensionTrack.BackgroundColor3 = Color3.fromRGB(65, 65, 65)
suspensionTrack.BorderSizePixel = 0
suspensionTrack.Text = ""
suspensionTrack.AutoButtonColor = false
suspensionTrack.Parent = MainFrame
Instance.new("UICorner", suspensionTrack).CornerRadius = UDim.new(1, 0)

local suspensionCenter = Instance.new("Frame")
suspensionCenter.Size = UDim2.new(0, 2, 1, 6)
suspensionCenter.AnchorPoint = Vector2.new(0.5, 0.5)
suspensionCenter.Position = UDim2.new(0.5, 0, 0.5, 0)
suspensionCenter.BackgroundColor3 = Color3.fromRGB(180, 180, 180)
suspensionCenter.BorderSizePixel = 0
suspensionCenter.Parent = suspensionTrack

local suspensionFill = Instance.new("Frame")
suspensionFill.BackgroundColor3 = Color3.fromRGB(0, 200, 220)
suspensionFill.BorderSizePixel = 0
suspensionFill.Parent = suspensionTrack

local suspensionKnob = Instance.new("TextButton")
suspensionKnob.Size = UDim2.new(0, 14, 0, 14)
suspensionKnob.AnchorPoint = Vector2.new(0.5, 0.5)
suspensionKnob.BackgroundColor3 = Color3.fromRGB(245, 245, 245)
suspensionKnob.BorderSizePixel = 0
suspensionKnob.Text = ""
suspensionKnob.AutoButtonColor = false
suspensionKnob.Parent = suspensionTrack
Instance.new("UICorner", suspensionKnob).CornerRadius = UDim.new(1, 0)

local function suspensionAlpha()
    return (selectedSuspensionOffset - SUSPENSION.MIN_OFFSET)
        / (SUSPENSION.MAX_OFFSET - SUSPENSION.MIN_OFFSET)
end

updateSuspensionUI = function()
    local alpha = math.clamp(suspensionAlpha(), 0, 1)
    suspensionKnob.Position = UDim2.new(alpha, 0, 0.5, 0)
    if alpha < 0.5 then
        suspensionFill.Position = UDim2.new(alpha, 0, 0, 0)
        suspensionFill.Size = UDim2.new(0.5 - alpha, 0, 1, 0)
    else
        suspensionFill.Position = UDim2.new(0.5, 0, 0, 0)
        suspensionFill.Size = UDim2.new(alpha - 0.5, 0, 1, 0)
    end

    if selectedSuspensionOffset < -0.01 then
        suspensionLabel.Text = string.format("ПОДВЕСКА: НИЖЕ %.2f", selectedSuspensionOffset)
    elseif selectedSuspensionOffset > 0.01 then
        suspensionLabel.Text = string.format("ПОДВЕСКА: ВЫШЕ +%.2f", selectedSuspensionOffset)
    else
        suspensionLabel.Text = "ПОДВЕСКА: СТАНДАРТ"
    end
end
updateSuspensionUI()

local suspensionDragging = false
local function updateSuspensionFromX(x)
    local width = suspensionTrack.AbsoluteSize.X
    if width <= 0 then return end
    local alpha = math.clamp((x - suspensionTrack.AbsolutePosition.X) / width, 0, 1)
    setSuspensionOffset(SUSPENSION.MIN_OFFSET + alpha * (SUSPENSION.MAX_OFFSET - SUSPENSION.MIN_OFFSET))
end
local function beginSuspensionDrag(input)
    if input.UserInputType == Enum.UserInputType.MouseButton1
        or input.UserInputType == Enum.UserInputType.Touch then
        suspensionDragging = true
        updateSuspensionFromX(input.Position.X)
    end
end

local suspensionSliderConnections = {}
suspensionSliderConnections[#suspensionSliderConnections + 1] = suspensionTrack.InputBegan:Connect(beginSuspensionDrag)
suspensionSliderConnections[#suspensionSliderConnections + 1] = suspensionKnob.InputBegan:Connect(beginSuspensionDrag)
suspensionSliderConnections[#suspensionSliderConnections + 1] = UIS.InputChanged:Connect(function(input)
    if suspensionDragging and (input.UserInputType == Enum.UserInputType.MouseMovement
        or input.UserInputType == Enum.UserInputType.Touch) then
        updateSuspensionFromX(input.Position.X)
    end
end)
suspensionSliderConnections[#suspensionSliderConnections + 1] = UIS.InputEnded:Connect(function(input)
    if input.UserInputType == Enum.UserInputType.MouseButton1
        or input.UserInputType == Enum.UserInputType.Touch then
        suspensionDragging = false
    end
end)

-- ==========================================
-- SUSPENSION LAB: live stiffness and damping controls
-- ==========================================
local tuningSliderConnections = {}

local function createTuningSlider(labelText, yLabel, yTrack, getter, setter)
    local label = Instance.new("TextLabel")
    label.Size = UDim2.new(1, -16, 0, 15)
    label.Position = UDim2.new(0, 8, 0, yLabel)
    label.BackgroundTransparency = 1
    label.Font = Enum.Font.GothamBold
    label.TextSize = 9
    label.TextColor3 = Color3.fromRGB(220, 220, 220)
    label.TextXAlignment = Enum.TextXAlignment.Left
    label.Parent = MainFrame

    local track = Instance.new("TextButton")
    track.Name = labelText:gsub("%s+", "") .. "Slider"
    track.Size = UDim2.new(1, -24, 0, 8)
    track.Position = UDim2.new(0, 12, 0, yTrack)
    track.BackgroundColor3 = Color3.fromRGB(65, 65, 65)
    track.BorderSizePixel = 0
    track.Text = ""
    track.AutoButtonColor = false
    track.Parent = MainFrame
    Instance.new("UICorner", track).CornerRadius = UDim.new(1, 0)

    local fill = Instance.new("Frame")
    fill.BackgroundColor3 = Color3.fromRGB(0, 200, 220)
    fill.BorderSizePixel = 0
    fill.Parent = track
    Instance.new("UICorner", fill).CornerRadius = UDim.new(1, 0)

    local knob = Instance.new("TextButton")
    knob.Size = UDim2.new(0, 14, 0, 14)
    knob.AnchorPoint = Vector2.new(0.5, 0.5)
    knob.BackgroundColor3 = Color3.fromRGB(245, 245, 245)
    knob.BorderSizePixel = 0
    knob.Text = ""
    knob.AutoButtonColor = false
    knob.Parent = track
    Instance.new("UICorner", knob).CornerRadius = UDim.new(1, 0)

    local dragging = false
    local function refresh()
        local value = getter()
        local alpha = math.clamp(
            (value - SUSPENSION_TUNING.MIN_SCALE)
                / (SUSPENSION_TUNING.MAX_SCALE - SUSPENSION_TUNING.MIN_SCALE),
            0, 1
        )
        label.Text = string.format("%s: %d%%", labelText, math.floor(value * 100 + 0.5))
        knob.Position = UDim2.new(alpha, 0, 0.5, 0)
        fill.Size = UDim2.new(alpha, 0, 1, 0)
    end

    local function updateFromX(x)
        local width = track.AbsoluteSize.X
        if width <= 0 then return end
        local alpha = math.clamp((x - track.AbsolutePosition.X) / width, 0, 1)
        local value = SUSPENSION_TUNING.MIN_SCALE
            + alpha * (SUSPENSION_TUNING.MAX_SCALE - SUSPENSION_TUNING.MIN_SCALE)
        setter(value)
        refresh()
    end

    local function beginDrag(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1
            or input.UserInputType == Enum.UserInputType.Touch then
            dragging = true
            updateFromX(input.Position.X)
        end
    end

    tuningSliderConnections[#tuningSliderConnections + 1] = track.InputBegan:Connect(beginDrag)
    tuningSliderConnections[#tuningSliderConnections + 1] = knob.InputBegan:Connect(beginDrag)
    tuningSliderConnections[#tuningSliderConnections + 1] = UIS.InputChanged:Connect(function(input)
        if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement
            or input.UserInputType == Enum.UserInputType.Touch) then
            updateFromX(input.Position.X)
        end
    end)
    tuningSliderConnections[#tuningSliderConnections + 1] = UIS.InputEnded:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1
            or input.UserInputType == Enum.UserInputType.Touch then
            dragging = false
        end
    end)

    refresh()
    return refresh
end

local refreshStiffnessSlider = createTuningSlider(
    "ЖЁСТКОСТЬ", 332, 351,
    function() return selectedStiffnessScale end,
    function(value) setSuspensionTuning("stiffness", value) end
)
local refreshDampingSlider = createTuningSlider(
    "ДЕМПФИРОВАНИЕ", 373, 392,
    function() return selectedDampingScale end,
    function(value) setSuspensionTuning("damping", value) end
)

updateSuspensionLabUI = function()
    refreshStiffnessSlider()
    refreshDampingSlider()
end
updateSuspensionLabUI()

local function createPresetButton(text, x, callback)
    local button = Instance.new("TextButton")
    button.Size = UDim2.new(0, 50, 0, 22)
    button.Position = UDim2.new(0, x, 0, 416)
    button.BackgroundColor3 = Color3.fromRGB(38, 48, 52)
    button.TextColor3 = Color3.fromRGB(235, 245, 245)
    button.Font = Enum.Font.GothamBold
    button.TextSize = 8
    button.Text = text
    button.BorderSizePixel = 0
    button.Parent = MainFrame
    Instance.new("UICorner", button).CornerRadius = UDim.new(0, 5)
    button.MouseButton1Click:Connect(callback)
    return button
end

createPresetButton("SOFT", 8, function() applySuspensionPreset(0.60, 0.65) end)
createPresetButton("STOCK", 65, function() applySuspensionPreset(1.00, 1.00) end)
createPresetButton("SPORT", 122, function() applySuspensionPreset(1.45, 1.25) end)

-- ==========================================
-- STUNT LAB POP-OUT PANEL
-- ==========================================
StuntFrame = Instance.new("Frame")
StuntFrame.Name = "StuntLabPanel"
StuntFrame.Size = UDim2.new(0, 0, 0, 0)
StuntFrame.BackgroundColor3 = Color3.fromRGB(20, 20, 20)
StuntFrame.BorderSizePixel = 0
StuntFrame.ClipsDescendants = true
StuntFrame.Visible = false
StuntFrame.Parent = ScreenGui
Instance.new("UICorner", StuntFrame).CornerRadius = UDim.new(0, 8)

local StuntTitle = Instance.new("TextLabel")
StuntTitle.Size = UDim2.new(1, -28, 0, 24)
StuntTitle.Position = UDim2.new(0, 8, 0, 3)
StuntTitle.BackgroundTransparency = 1
StuntTitle.Text = "STUNT LAB • AIR PHYSICS / ARMED"
StuntTitle.TextColor3 = Color3.fromRGB(255, 185, 90)
StuntTitle.Font = Enum.Font.GothamBold
StuntTitle.TextSize = 10
StuntTitle.TextXAlignment = Enum.TextXAlignment.Left
StuntTitle.Parent = StuntFrame

local StuntClose = Instance.new("TextButton")
StuntClose.Size = UDim2.new(0, 22, 0, 22)
StuntClose.Position = UDim2.new(1, -25, 0, 4)
StuntClose.BackgroundColor3 = Color3.fromRGB(55, 45, 35)
StuntClose.Text = "×"
StuntClose.TextColor3 = Color3.fromRGB(255, 235, 210)
StuntClose.Font = Enum.Font.GothamBold
StuntClose.TextSize = 16
StuntClose.BorderSizePixel = 0
StuntClose.Parent = StuntFrame
Instance.new("UICorner", StuntClose).CornerRadius = UDim.new(0, 5)

local function createStuntButton(text, yPos, callback)
    local button = Instance.new("TextButton")
    button.Size = UDim2.new(1, -16, 0, 27)
    button.Position = UDim2.new(0, 8, 0, yPos)
    button.BackgroundColor3 = Color3.fromRGB(45, 37, 25)
    button.Text = text
    button.TextColor3 = Color3.fromRGB(235, 225, 210)
    button.Font = Enum.Font.GothamBold
    button.TextSize = 9
    button.BorderSizePixel = 0
    button.Parent = StuntFrame
    Instance.new("UICorner", button).CornerRadius = UDim.new(0, 6)
    button.MouseButton1Click:Connect(function()
        callback()
        updateButtons()
    end)
    return button
end

btnBackflip = createStuntButton("↶ BACKFLIP • ВЫКЛ", 32, function()
    requestAirStunt("BACKFLIP", "pitch", 1)
end)
btnFrontflip = createStuntButton("↷ FRONTFLIP • ВЫКЛ", 63, function()
    requestAirStunt("FRONTFLIP", "pitch", -1)
end)
btnBarrelLeft = createStuntButton("⟲ БОЧКА L • ВЫКЛ", 94, function()
    requestAirStunt("BARREL LEFT", "roll", 1)
end)
btnBarrelRight = createStuntButton("⟳ БОЧКА R • ВЫКЛ", 125, function()
    requestAirStunt("BARREL RIGHT", "roll", -1)
end)
btnYaw360 = createStuntButton("↻ 360° YAW • ВЫКЛ", 156, function()
    requestAirStunt("360 YAW", "yaw", 1)
end)
btnAirBrake = createStuntButton("🛬 AIR BRAKE • ВЫКЛ", 187, toggleAirBrake)

local StuntHint = Instance.new("TextLabel")
StuntHint.Size = UDim2.new(1, -16, 0, 35)
StuntHint.Position = UDim2.new(0, 8, 0, 218)
StuntHint.BackgroundTransparency = 1
StuntHint.Text = "SELECT A TRICK BEFORE TAKEOFF\nIt starts when all 4 wheels leave the ground"
StuntHint.TextColor3 = Color3.fromRGB(155, 155, 155)
StuntHint.Font = Enum.Font.Gotham
StuntHint.TextSize = 8
StuntHint.TextWrapped = true
StuntHint.Parent = StuntFrame
updateButtons()

toggleStuntPanel = function()
    isStuntPanelOpen = not isStuntPanelOpen
    if isStuntPanelOpen then
        syncMenuPosition()
        StuntFrame.Visible = true
        TweenService:Create(
            StuntFrame,
            TweenInfo.new(0.2, Enum.EasingStyle.Quart, Enum.EasingDirection.Out),
            {Size = UDim2.new(0, 196, 0, 260)}
        ):Play()
        if btnStuntOpen then
            btnStuntOpen.Text = "🤸 STUNT LAB • OPEN"
            btnStuntOpen.BackgroundColor3 = Color3.fromRGB(80, 55, 25)
        end
    else
        TweenService:Create(
            StuntFrame,
            TweenInfo.new(0.18, Enum.EasingStyle.Quart, Enum.EasingDirection.Out),
            {Size = UDim2.new(0, 0, 0, 0)}
        ):Play()
        task.delay(0.2, function()
            if StuntFrame and not isStuntPanelOpen then StuntFrame.Visible = false end
        end)
        if btnStuntOpen then
            btnStuntOpen.Text = "🤸 STUNT LAB"
            btnStuntOpen.BackgroundColor3 = Color3.fromRGB(30, 30, 30)
        end
    end
end

StuntClose.MouseButton1Click:Connect(function()
    if isStuntPanelOpen then toggleStuntPanel() end
end)

local isMenuOpen = false
local function toggleMenu()
    if isMenuOpen and isStuntPanelOpen and toggleStuntPanel then
        toggleStuntPanel()
    end
    isMenuOpen = not isMenuOpen
    local targetSize = isMenuOpen and UDim2.new(0, 180, 0, 480) or UDim2.new(0, 0, 0, 0)
    TweenService:Create(MainFrame, TweenInfo.new(0.2, Enum.EasingStyle.Quart, Enum.EasingDirection.Out), {Size = targetSize}):Play()
    TweenService:Create(ToggleBtn, TweenInfo.new(0.2), {Rotation = isMenuOpen and 90 or 0}):Play()
end

local dragging, dragInput, dragStart, startPos, didMove = false, nil, nil, nil, false
local inputConnections = {}

inputConnections[#inputConnections + 1] = ToggleBtn.InputBegan:Connect(function(input)
    if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
        dragging, didMove, dragStart, startPos = true, false, input.Position, ToggleBtn.Position
    end
end)
inputConnections[#inputConnections + 1] = ToggleBtn.InputChanged:Connect(function(input)
    if input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch then
        dragInput = input
    end
end)
inputConnections[#inputConnections + 1] = UIS.InputChanged:Connect(function(input)
    if input == dragInput and dragging then
        local delta = input.Position - dragStart
        if delta.Magnitude > 3 then didMove = true end
        ToggleBtn.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + delta.X, startPos.Y.Scale, startPos.Y.Offset + delta.Y)
        syncMenuPosition()
    end
end)
inputConnections[#inputConnections + 1] = UIS.InputEnded:Connect(function(input)
    if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
        dragging, dragInput = false, nil
    end
end)
ToggleBtn.MouseButton1Click:Connect(function()
    if didMove then didMove = false; return end
    toggleMenu()
end)

-- ==========================================
-- 7. ЗАВЕРШЕНИЕ И ОЧИСТКА
-- ==========================================
local stopEventConnection
local shuttingDown = false
local function shutdown(removeGui)
    if shuttingDown then return end
    shuttingDown = true

    stopHydra()
    stopSway()
    stopLean()
    stopDrift()
    stopDrift2()
    stopWaveHop()
    stopStunt(true)
    stopAirBrake()
    restoreSuspensionState()

    if heartbeatConnection then
        heartbeatConnection:Disconnect()
        heartbeatConnection = nil
    end

    for _, connection in ipairs(inputConnections) do
        pcall(function() connection:Disconnect() end)
    end
    table.clear(inputConnections)
    for _, connection in ipairs(angleSliderConnections) do
        pcall(function() connection:Disconnect() end)
    end
    table.clear(angleSliderConnections)
    for _, connection in ipairs(suspensionSliderConnections) do
        pcall(function() connection:Disconnect() end)
    end
    table.clear(suspensionSliderConnections)
    for _, connection in ipairs(tuningSliderConnections) do
        pcall(function() connection:Disconnect() end)
    end
    table.clear(tuningSliderConnections)

    if stopEventConnection then
        pcall(function() stopEventConnection:Disconnect() end)
        stopEventConnection = nil
    end
    if stopEvent and stopEvent.Parent then
        pcall(function() stopEvent:Destroy() end)
    end

    if removeGui and ScreenGui and ScreenGui.Parent then
        ScreenGui:Destroy()
    end
end

stopEventConnection = stopEvent.Event:Connect(function()
    shutdown(true)
end)

ScreenGui.Destroying:Connect(function()
    shutdown(false)
end)

if script then
    script.Destroying:Connect(function()
        shutdown(true)
    end)
end