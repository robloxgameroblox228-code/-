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

-- ==========================================
-- 0. ОЧИСТКА СТАРОГО
-- ==========================================
local HYDRAULICS_BUILD = "SL-2026.12.30-DRIFT-BRAKES-RWD-BIAS1"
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
local isDrift2On = false
local drift2Car, drift2Coroutine = nil, nil
local driftTuneSnapshot = nil
local hydraCoroutine, swayCoroutine, leanCoroutine, driftCoroutine = nil, nil, nil, nil
local btnHydra, btnSway, btnLean, btnDrift, btnDrift2, btnWaveHop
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
    DRIFT2_STIFFNESS = 0.55, -- less floaty, closer to normal Drift response
    DRIFT2_DAMPING = 0.62,
}

-- Standard Drift inherits the previous V2 feel, as requested.
local DRIFT = {
    BOOST_ACCEL       = 28,
    YAW_RATE          = 1.15,
    YAW_FULL_SPEED    = 24,
    LOW_SPEED_RATE    = 0.25,
    STEER_RESPONSE    = 5.5,
    YAW_TORQUE_SCALE  = 850,
    YAW_TORQUE_MIN    = 18000,
    UPDATE_RATE       = 0.03,
}

-- Drift V2: stronger near-original yaw, but with a smoother steering ramp.
local DRIFT2 = {
    BOOST_ACCEL       = 32,    -- stronger throttle push than standard Drift
    YAW_RATE          = 2.55,  -- high maximum yaw authority
    YAW_FULL_SPEED    = 24,
    LOW_SPEED_RATE    = 0.45,
    STEER_RESPONSE    = 7.0,   -- quick input tracking
    STEER_RATE_LIMIT  = 3.8,   -- limits how quickly steering assistance ramps, not its final strength
    YAW_TORQUE_SCALE  = 1500,
    YAW_TORQUE_MIN    = 35000,
    UPDATE_RATE       = 0.03,
}


-- Temporary A-Chassis Tune overrides used only while a Drift mode is active.
local DRIFT_TUNE = {
    BRAKE_MULTIPLIER = 1.35,
    PARKING_BRAKE_MULTIPLIER = 1.15,
    REAR_TORQUE_BIAS = 1.0, -- A-Chassis AWD: 1.0 = 100% rear torque bias
}

local function findAChassisTuneModule(car)
    if not car then return nil end

    local preferred = nil
    local fallback = nil
    for _, item in ipairs(car:GetDescendants()) do
        if item:IsA("ModuleScript") then
            if item.Name == "A-Chassis Tune" then
                preferred = item
                break
            elseif item.Name == "Tune" and item.Parent and item.Parent.Name == "A-Chassis Tune" then
                fallback = item
            end
        end
    end
    return preferred or fallback
end

local function applyDriftVehicleTune(car, modeName)
    if driftTuneSnapshot and driftTuneSnapshot.car == car then
        return true
    elseif driftTuneSnapshot then
        local oldCar = driftTuneSnapshot.car
        if oldCar then
            local oldTune = driftTuneSnapshot.tune
            if oldTune then
                pcall(function()
                    oldTune.BrakeForce = driftTuneSnapshot.brakeForce
                    if driftTuneSnapshot.parkingBrakeForce ~= nil then
                        oldTune.PBrakeForce = driftTuneSnapshot.parkingBrakeForce
                    end
                    if driftTuneSnapshot.torqueVector ~= nil then
                        oldTune.TorqueVector = driftTuneSnapshot.torqueVector
                    end
                end)
            end
        end
        driftTuneSnapshot = nil
    end

    local tuneModule = findAChassisTuneModule(car)
    if not tuneModule then
        warn("[HydraulicsUI] " .. modeName .. ": не найден ModuleScript A-Chassis Tune; усиление штатных тормозов и RWD-bias не применены.")
        return false
    end

    local ok, tune = pcall(require, tuneModule)
    if not ok or type(tune) ~= "table" or type(tune.BrakeForce) ~= "number" then
        warn("[HydraulicsUI] " .. modeName .. ": не удалось безопасно прочитать A-Chassis Tune.")
        return false
    end

    driftTuneSnapshot = {
        car = car,
        tuneModule = tuneModule,
        tune = tune,
        brakeForce = tune.BrakeForce,
        parkingBrakeForce = tune.PBrakeForce,
        torqueVector = tune.TorqueVector,
        drivetrain = tune.Config,
    }

    tune.BrakeForce = driftTuneSnapshot.brakeForce * DRIFT_TUNE.BRAKE_MULTIPLIER
    if type(tune.PBrakeForce) == "number" then
        tune.PBrakeForce = driftTuneSnapshot.parkingBrakeForce * DRIFT_TUNE.PARKING_BRAKE_MULTIPLIER
    end

    if tune.Config == "AWD" and type(tune.TorqueVector) == "number" then
        tune.TorqueVector = DRIFT_TUNE.REAR_TORQUE_BIAS
        print("[HydraulicsUI] " .. modeName .. ": тормоза усилены, AWD настроен на 100% задний torque bias.")
    elseif tune.Config == "RWD" then
        print("[HydraulicsUI] " .. modeName .. ": тормоза усилены; машина уже RWD.")
    elseif tune.Config == "FWD" then
        warn("[HydraulicsUI] " .. modeName .. ": тормоза усилены, но Tune.Config=FWD. Безопасно переключить уже запущенный A-Chassis FWD в RWD этим способом нельзя.")
    else
        warn("[HydraulicsUI] " .. modeName .. ": тормоза усилены; тип привода не распознан, RWD не менял.")
    end

    return true
end

local function restoreDriftVehicleTune(car)
    local snapshot = driftTuneSnapshot
    if not snapshot or (car and snapshot.car ~= car) then return end

    local tune = snapshot.tune
    if tune then
        pcall(function()
            tune.BrakeForce = snapshot.brakeForce
            if snapshot.parkingBrakeForce ~= nil then
                tune.PBrakeForce = snapshot.parkingBrakeForce
            end
            if snapshot.torqueVector ~= nil then
                tune.TorqueVector = snapshot.torqueVector
            end
        end)
    end
    driftTuneSnapshot = nil
end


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
end

-- ==========================================
-- 4. ФИЗИКА
-- ==========================================
local function stopHydra()
    isHydraOn = false; safeCancel(hydraCoroutine); hydraCoroutine = nil
    if hydraCar then cleanTune(hydraCar, "Tune_Hydra") end
    hydraCar = nil; updateButtons()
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
        restoreDriftVehicleTune(driftCar)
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
        restoreDriftVehicleTune(drift2Car)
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

-- 4.1 ПОДПРЫГИВАНИЯ
local function toggleHydra()
    local car = getVehicle()
    if not car then warn("[HydraulicsUI] Сначала сядь на водительское место."); return end
    local chassis = getChassis(car)
    if not chassis then warn("[HydraulicsUI] Не удалось определить основную сборку машины."); return end

    if isHydraOn and hydraCar ~= car then stopHydra() end
    if isHydraOn then stopHydra(); return end

    isHydraOn = true; hydraCar = car; updateButtons()

    hydraCoroutine = task.spawn(function()
        while isHydraOn do
            local v = getVehicle(); if not v or v ~= hydraCar then isHydraOn = false; break end
            local ch = getChassis(v); if not ch then isHydraOn = false; break end

            if math.abs(ch.AssemblyLinearVelocity.Y) < 2 then
                local mass = getSafeMass(ch)
                local bv = Instance.new("BodyVelocity")
                bv.Name = "Tune_Hydra"
                bv.Velocity = Vector3.new(0, 10.5, 0)
                bv.MaxForce = Vector3.new(0, math.max(mass * 500, 150000), 0)
                bv.Parent = ch
                task.wait(0.05)
                if bv and bv.Parent then bv:Destroy() end
            end
            task.wait(0.4)
        end
        if hydraCar then cleanTune(hydraCar, "Tune_Hydra") end
        isHydraOn = false; hydraCar = nil; updateButtons()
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

    applyDriftVehicleTune(car, "DRIFT")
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
    yaw.MaxTorque = Vector3.new(0, math.max(getSafeMass(chassis) * DRIFT.YAW_TORQUE_SCALE, DRIFT.YAW_TORQUE_MIN), 0)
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
        restoreDriftVehicleTune(driftCar)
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
    applyDriftVehicleTune(car, "DRIFT V2")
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
    yaw.MaxTorque = Vector3.new(0, math.max(getSafeMass(chassis) * DRIFT2.YAW_TORQUE_SCALE, DRIFT2.YAW_TORQUE_MIN), 0)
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
            local blend = 1 - math.exp(-DRIFT2.STEER_RESPONSE * dt)
            local blendedSteer = smoothedSteer + (targetSteer - smoothedSteer) * blend
            local maxSteerStep = DRIFT2.STEER_RATE_LIMIT * dt
            smoothedSteer += math.clamp(
                blendedSteer - smoothedSteer,
                -maxSteerStep,
                maxSteerStep
            )

            local throttle = math.clamp(seat.ThrottleFloat, 0, 1)
            local velocity = chassis.AssemblyLinearVelocity
            local horizontalSpeed = Vector3.new(velocity.X, 0, velocity.Z).Magnitude
            local mass = getSafeMass(chassis)

            -- Keep the launch boost horizontal even if the body is slightly pitched.
            local forward = Vector3.new(chassis.CFrame.LookVector.X, 0, chassis.CFrame.LookVector.Z)
            if forward.Magnitude > 1e-4 then
                boost.Force = forward.Unit * (mass * DRIFT2.BOOST_ACCEL * throttle)
            else
                boost.Force = Vector3.zero
            end

            -- Strong assist from low speed, increasing smoothly with horizontal road speed.
            local speedFactor = math.clamp(horizontalSpeed / DRIFT2.YAW_FULL_SPEED, 0, 1)
            local assist = DRIFT2.LOW_SPEED_RATE + (1 - DRIFT2.LOW_SPEED_RATE) * speedFactor
            yaw.AngularVelocity = Vector3.new(0, -smoothedSteer * DRIFT2.YAW_RATE * assist, 0)

            task.wait(DRIFT2.UPDATE_RATE)
        end

        if boost and boost.Parent then boost:Destroy() end
        if yaw and yaw.Parent then yaw:Destroy() end
        if attachment and attachment.Parent then attachment:Destroy() end
        restoreDriftVehicleTune(drift2Car)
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

local function syncMenuPosition()
    MainFrame.Position = UDim2.new(
        ToggleBtn.Position.X.Scale, ToggleBtn.Position.X.Offset + 42,
        ToggleBtn.Position.Y.Scale, ToggleBtn.Position.Y.Offset
    )
end
syncMenuPosition()

local Title = Instance.new("TextLabel")
Title.Size = UDim2.new(1, 0, 0, 20)
Title.BackgroundTransparency = 1
Title.Text = "ГИДРАВЛИКА • SUSPENSION LAB v1"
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

local isMenuOpen = false
local function toggleMenu()
    isMenuOpen = not isMenuOpen
    local targetSize = isMenuOpen and UDim2.new(0, 180, 0, 446) or UDim2.new(0, 0, 0, 0)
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

-- ==========================================
-- HYDRO CONTROLS: independent selectable hydraulic poses
-- Isolated add-on. Legacy hop/drift/lean/sway functions remain unchanged.
-- ==========================================
local hydroMode = nil
local hydroGeneration = 0
local hydroCar = nil
local hydroSprings = nil
local hydroCurrentPose = {FL = 0, FR = 0, RL = 0, RR = 0}
local hydroAnimationThread = nil
local hydroBounceThread = nil
local hydroUiConnections = {}
local hydroHeartbeatConnection = nil

local hydroPower = 1.35
local HYDRO_MAX_TOTAL_OFFSET = 0.70 -- keep within measured suspension travel

local HYDRO_POSES = {
    NOSE_UP = {label = "NOSE UP", values = {FL = 0.56, FR = 0.56, RL = -0.34, RR = -0.34}},
    REAR_UP = {label = "REAR UP", values = {FL = -0.34, FR = -0.34, RL = 0.56, RR = 0.56}},
    LEFT_TILT = {label = "LEFT TILT", values = {FL = 0.56, FR = -0.35, RL = 0.56, RR = -0.35}},
    RIGHT_TILT = {label = "RIGHT TILT", values = {FL = -0.35, FR = 0.56, RL = -0.35, RR = 0.56}},
    THREE_WHEEL = {label = "3-WHEEL", values = {FL = 0.65, FR = -0.38, RL = -0.38, RR = -0.38}},
    DIAGONAL = {label = "DIAGONAL", values = {FL = 0.58, FR = -0.36, RL = -0.36, RR = 0.58}},
    LOWRIDER = {label = "LOWRIDER", values = {FL = -0.48, FR = -0.48, RL = -0.48, RR = -0.48}},
    HIGH_RIDE = {label = "HIGH RIDE", values = {FL = 0.48, FR = 0.48, RL = 0.48, RR = 0.48}},
}

local hydroButton = Instance.new("TextButton")
hydroButton.Name = "HydroControlsToggle"
hydroButton.Size = UDim2.new(0, 46, 0, 35)
hydroButton.Position = UDim2.new(0, 20, 0.5, 43)
hydroButton.BackgroundColor3 = Color3.fromRGB(18, 30, 35)
hydroButton.Text = "HYDRO"
hydroButton.TextColor3 = Color3.fromRGB(85, 235, 230)
hydroButton.Font = Enum.Font.GothamBold
hydroButton.TextSize = 9
hydroButton.BorderSizePixel = 0
hydroButton.ZIndex = 25
hydroButton.Parent = ScreenGui
Instance.new("UICorner", hydroButton).CornerRadius = UDim.new(0, 8)
local hydroButtonStroke = Instance.new("UIStroke")
hydroButtonStroke.Color = Color3.fromRGB(0, 205, 215)
hydroButtonStroke.Transparency = 0.2
hydroButtonStroke.Thickness = 1
hydroButtonStroke.Parent = hydroButton

local hydroPanel = Instance.new("Frame")
hydroPanel.Name = "HydroControlsPanel"
hydroPanel.Size = UDim2.new(0, 232, 0, 402)
hydroPanel.Position = UDim2.new(0, 250, 0.5, -201)
hydroPanel.BackgroundColor3 = Color3.fromRGB(15, 21, 25)
hydroPanel.BorderSizePixel = 0
hydroPanel.Visible = false
hydroPanel.ZIndex = 25
hydroPanel.Parent = ScreenGui
Instance.new("UICorner", hydroPanel).CornerRadius = UDim.new(0, 10)
local hydroPanelStroke = Instance.new("UIStroke")
hydroPanelStroke.Color = Color3.fromRGB(0, 205, 215)
hydroPanelStroke.Transparency = 0.22
hydroPanelStroke.Thickness = 1
hydroPanelStroke.Parent = hydroPanel

local hydroTitle = Instance.new("TextLabel")
hydroTitle.Size = UDim2.new(1, -42, 0, 22)
hydroTitle.Position = UDim2.new(0, 10, 0, 8)
hydroTitle.BackgroundTransparency = 1
hydroTitle.Text = "HYDRO CONTROLS"
hydroTitle.TextColor3 = Color3.fromRGB(100, 245, 235)
hydroTitle.Font = Enum.Font.GothamBold
hydroTitle.TextSize = 12
hydroTitle.TextXAlignment = Enum.TextXAlignment.Left
hydroTitle.ZIndex = 26
hydroTitle.Parent = hydroPanel

local hydroClose = Instance.new("TextButton")
hydroClose.Size = UDim2.new(0, 22, 0, 22)
hydroClose.Position = UDim2.new(1, -30, 0, 7)
hydroClose.BackgroundColor3 = Color3.fromRGB(40, 48, 52)
hydroClose.Text = "×"
hydroClose.TextColor3 = Color3.fromRGB(225, 235, 235)
hydroClose.Font = Enum.Font.GothamBold
hydroClose.TextSize = 15
hydroClose.BorderSizePixel = 0
hydroClose.ZIndex = 27
hydroClose.Parent = hydroPanel
Instance.new("UICorner", hydroClose).CornerRadius = UDim.new(0, 5)

local hydroStatus = Instance.new("TextLabel")
hydroStatus.Size = UDim2.new(1, -20, 0, 23)
hydroStatus.Position = UDim2.new(0, 10, 0, 34)
hydroStatus.BackgroundColor3 = Color3.fromRGB(25, 34, 38)
hydroStatus.Text = "ГОТОВ • ВЫБЕРИ РЕЖИМ"
hydroStatus.TextColor3 = Color3.fromRGB(205, 225, 226)
hydroStatus.Font = Enum.Font.GothamBold
hydroStatus.TextSize = 9
hydroStatus.BorderSizePixel = 0
hydroStatus.ZIndex = 26
hydroStatus.Parent = hydroPanel
Instance.new("UICorner", hydroStatus).CornerRadius = UDim.new(0, 5)

local hydroModeButtons = {}
local function getHydroModeLabel(name)
    local pose = HYDRO_POSES[name]
    if pose then return pose.label end
    if name == "BOUNCE" then return "HYDRO BOUNCE" end
    if name == "STREET_DANCE" then return "STREET DANCE" end
    if name == "JACKHAMMER" then return "JACKHAMMER" end
    if name == "CORNER_CRAWL" then return "CORNER CRAWL" end
    if name == "CROSS_FIRE" then return "CROSS FIRE" end
    if name == "FOUR_PUMP" then return "FOUR PUMP" end
    if name == "SIDEWINDER" then return "SIDEWINDER" end
    return tostring(name)
end

local function updateHydroButtons()
    for name, button in pairs(hydroModeButtons) do
        local active = hydroMode == name
        button.BackgroundColor3 = active and Color3.fromRGB(0, 115, 126) or Color3.fromRGB(34, 46, 51)
        button.TextColor3 = active and Color3.fromRGB(255, 255, 255) or Color3.fromRGB(220, 232, 234)
        button.Text = (active and "● " or "") .. getHydroModeLabel(name)
    end
    if hydroMode then
        hydroStatus.Text = getHydroModeLabel(hydroMode) .. " • АКТИВЕН"
    else
        hydroStatus.Text = "ГОТОВ • ВЫБЕРИ РЕЖИМ"
    end
end

local function createHydroModeButton(name, label, x, y, width)
    local button = Instance.new("TextButton")
    button.Name = "Hydro_" .. name
    button.Size = UDim2.new(0, width, 0, 27)
    button.Position = UDim2.new(0, x, 0, y)
    button.BackgroundColor3 = Color3.fromRGB(34, 46, 51)
    button.Text = label
    button.TextColor3 = Color3.fromRGB(220, 232, 234)
    button.Font = Enum.Font.GothamBold
    button.TextSize = 9
    button.BorderSizePixel = 0
    button.AutoButtonColor = true
    button.ZIndex = 26
    button.Parent = hydroPanel
    Instance.new("UICorner", button).CornerRadius = UDim.new(0, 6)
    hydroModeButtons[name] = button
    return button
end

local function hydroHasConflictingMode()
    return isHydraOn or isSwayOn or isLeanOn or isDriftOn or isDrift2On or isWaveHopOn
end

local function getHydroSpringMap(car)
    if not car or not prepareSuspensionState(car) then return nil end
    local wheels = car:FindFirstChild("Wheels")
    if not wheels then return nil end
    local result = {}
    for _, wheelName in ipairs({"FL", "FR", "RL", "RR"}) do
        local wheel = wheels:FindFirstChild(wheelName)
        local spring = wheel and wheel:FindFirstChild("Spring")
        if not spring or not spring:IsA("SpringConstraint") then return nil end
        result[wheelName] = spring
    end
    return result
end

local function scaleHydroPulse(value)
    local powered = value * hydroPower
    local minPulse = -HYDRO_MAX_TOTAL_OFFSET - selectedSuspensionOffset
    local maxPulse = HYDRO_MAX_TOTAL_OFFSET - selectedSuspensionOffset
    return math.clamp(powered, minPulse, maxPulse)
end

local function hydroTransition(target, duration, generation, car, springMap)
    local from = {FL = hydroCurrentPose.FL, FR = hydroCurrentPose.FR, RL = hydroCurrentPose.RL, RR = hydroCurrentPose.RR}
    local scaledTarget = {}
    for _, wheelName in ipairs({"FL", "FR", "RL", "RR"}) do
        scaledTarget[wheelName] = scaleHydroPulse(target[wheelName] or 0)
    end
    local started = os.clock()
    while true do
        if generation ~= hydroGeneration or suspensionCar ~= car then return false end
        local alpha = math.clamp((os.clock() - started) / duration, 0, 1)
        local eased = alpha * alpha * (3 - 2 * alpha)
        for _, wheelName in ipairs({"FL", "FR", "RL", "RR"}) do
            local value = from[wheelName] + (scaledTarget[wheelName] - from[wheelName]) * eased
            hydroCurrentPose[wheelName] = value
            suspensionPulses[springMap[wheelName]] = value
        end
        applySuspensionSettings()
        if alpha >= 1 then break end
        task.wait()
    end
    return true
end

local function stopHydroControls(reason, smooth)
    if not hydroMode and not hydroCar then return end
    local car = hydroCar
    hydroMode = nil
    hydroGeneration += 1
    local generation = hydroGeneration
    safeCancel(hydroBounceThread)
    hydroBounceThread = nil
    safeCancel(hydroAnimationThread)
    hydroAnimationThread = nil

    if car and suspensionCar == car and hydroSprings then
        if smooth then
            hydroAnimationThread = task.spawn(function()
                hydroTransition({FL = 0, FR = 0, RL = 0, RR = 0}, 0.62, generation, car, hydroSprings)
                if generation == hydroGeneration then
                    hydroCar = nil
                    hydroSprings = nil
                    hydroCurrentPose = {FL = 0, FR = 0, RL = 0, RR = 0}
                end
            end)
        else
            for _, wheelName in ipairs({"FL", "FR", "RL", "RR"}) do
                local spring = hydroSprings[wheelName]
                if spring then suspensionPulses[spring] = 0 end
            end
            applySuspensionSettings()
            hydroCar = nil
            hydroSprings = nil
            hydroCurrentPose = {FL = 0, FR = 0, RL = 0, RR = 0}
        end
    else
        hydroCar = nil
        hydroSprings = nil
        hydroCurrentPose = {FL = 0, FR = 0, RL = 0, RR = 0}
    end
    updateHydroButtons()
    if reason then hydroStatus.Text = reason end
end

local function toggleHydroMode(name)
    if hydroMode == name then
        stopHydroControls("РЕЖИМ ВЫКЛЮЧЕН", true)
        return
    end

    local car = getVehicle()
    local chassis = car and getChassis(car)
    if not car or not chassis then
        hydroPanel.Visible = true
        hydroStatus.Text = "СЯДЬ НА ВОДИТЕЛЬСКОЕ МЕСТО"
        return
    end
    if chassis.AssemblyLinearVelocity.Magnitude > 1.5 then
        hydroPanel.Visible = true
        hydroStatus.Text = "ОСТАНОВИСЬ ПЕРЕД ВКЛЮЧЕНИЕМ"
        return
    end
    if hydroHasConflictingMode() then
        hydroPanel.Visible = true
        hydroStatus.Text = "ВЫКЛЮЧИ СТАРЫЕ РЕЖИМЫ"
        return
    end

    local springMap = getHydroSpringMap(car)
    if not springMap then
        hydroPanel.Visible = true
        hydroStatus.Text = "НУЖНЫ 4 ПРУЖИНЫ FL/FR/RL/RR"
        return
    end

    local target = HYDRO_POSES[name] and HYDRO_POSES[name].values
    local isPatternMode = name == "BOUNCE" or name == "STREET_DANCE"
        or name == "JACKHAMMER" or name == "CORNER_CRAWL"
        or name == "CROSS_FIRE" or name == "FOUR_PUMP" or name == "SIDEWINDER"
    if not target and not isPatternMode then return end

    hydroGeneration += 1
    local generation = hydroGeneration
    safeCancel(hydroAnimationThread)
    safeCancel(hydroBounceThread)
    hydroAnimationThread = nil
    hydroBounceThread = nil
    hydroMode = name
    hydroCar = car
    hydroSprings = springMap
    updateHydroButtons()

    local jackUp = {FL = 0.62, FR = 0.62, RL = 0.62, RR = 0.62}
    local jackDown = {FL = -0.44, FR = -0.44, RL = -0.44, RR = -0.44}
    local neutral = {FL = 0, FR = 0, RL = 0, RR = 0}
    local crossA = HYDRO_POSES.DIAGONAL.values
    local crossB = {FL = -0.36, FR = 0.58, RL = 0.58, RR = -0.36}
    local cornerFL = {FL = 0.65, FR = -0.38, RL = -0.38, RR = -0.38}
    local cornerFR = {FL = -0.38, FR = 0.65, RL = -0.38, RR = -0.38}
    local cornerRL = {FL = -0.38, FR = -0.38, RL = 0.65, RR = -0.38}
    local cornerRR = {FL = -0.38, FR = -0.38, RL = -0.38, RR = 0.65}
    local patterns = {
        BOUNCE = {
            poses = {HYDRO_POSES.NOSE_UP.values, HYDRO_POSES.REAR_UP.values},
            duration = 0.72, pause = 0.34,
        },
        STREET_DANCE = {
            poses = {
                HYDRO_POSES.THREE_WHEEL.values,
                HYDRO_POSES.LEFT_TILT.values,
                HYDRO_POSES.DIAGONAL.values,
                HYDRO_POSES.RIGHT_TILT.values,
            },
            duration = 0.78, pause = 0.32,
        },
        JACKHAMMER = {
            poses = {jackUp, jackDown},
            duration = 0.42, pause = 0.20,
        },
        CORNER_CRAWL = {
            poses = {cornerFL, cornerFR, cornerRR, cornerRL},
            duration = 0.58, pause = 0.18,
        },
        CROSS_FIRE = {
            poses = {crossA, neutral, crossB, neutral},
            duration = 0.66, pause = 0.22,
        },
        FOUR_PUMP = {
            poses = {
                {FL = 0.58, FR = 0.58, RL = 0.58, RR = 0.58},
                {FL = -0.48, FR = -0.48, RL = -0.48, RR = -0.48},
            },
            duration = 0.72, pause = 0.28,
        },
        SIDEWINDER = {
            poses = {
                HYDRO_POSES.LEFT_TILT.values,
                neutral,
                HYDRO_POSES.RIGHT_TILT.values,
                neutral,
            },
            duration = 0.70, pause = 0.22,
        },
    }

    hydroAnimationThread = task.spawn(function()
        local pattern = patterns[name]
        local initialTarget = target or (pattern and pattern.poses[1]) or HYDRO_POSES.NOSE_UP.values
        if not hydroTransition(initialTarget, 0.82, generation, car, springMap) then return end

        if pattern then
            hydroBounceThread = task.spawn(function()
                local index = 0
                while generation == hydroGeneration and hydroMode == name do
                    index = (index % #pattern.poses) + 1
                    if not hydroTransition(pattern.poses[index], pattern.duration, generation, car, springMap) then break end
                    task.wait(pattern.pause)
                end
            end)
        end
    end)
end

local hydroModeLayout = {
    {"NOSE_UP", "NOSE UP", 10, 66},
    {"REAR_UP", "REAR UP", 120, 66},
    {"LEFT_TILT", "LEFT TILT", 10, 99},
    {"RIGHT_TILT", "RIGHT TILT", 120, 99},
    {"THREE_WHEEL", "3-WHEEL", 10, 132},
    {"DIAGONAL", "DIAGONAL", 120, 132},
    {"LOWRIDER", "LOWRIDER", 10, 165},
    {"HIGH_RIDE", "HIGH RIDE", 120, 165},
    {"CORNER_CRAWL", "CORNER CRAWL", 10, 264},
    {"CROSS_FIRE", "CROSS FIRE", 120, 264},
    {"FOUR_PUMP", "FOUR PUMP", 10, 297},
    {"SIDEWINDER", "SIDEWINDER", 120, 297},
}
for _, entry in ipairs(hydroModeLayout) do
    local name, label, x, y = entry[1], entry[2], entry[3], entry[4]
    local button = createHydroModeButton(name, label, x, y, 102)
    hydroUiConnections[#hydroUiConnections + 1] = button.MouseButton1Click:Connect(function()
        toggleHydroMode(name)
    end)
end

local bounceButton = createHydroModeButton("BOUNCE", "HYDRO BOUNCE", 10, 198, 102)
hydroUiConnections[#hydroUiConnections + 1] = bounceButton.MouseButton1Click:Connect(function()
    toggleHydroMode("BOUNCE")
end)

local danceButton = createHydroModeButton("STREET_DANCE", "STREET DANCE", 10, 231, 102)
hydroUiConnections[#hydroUiConnections + 1] = danceButton.MouseButton1Click:Connect(function()
    toggleHydroMode("STREET_DANCE")
end)

local jackhammerButton = createHydroModeButton("JACKHAMMER", "JACKHAMMER", 120, 231, 102)
hydroUiConnections[#hydroUiConnections + 1] = jackhammerButton.MouseButton1Click:Connect(function()
    toggleHydroMode("JACKHAMMER")
end)

local resetHydroButton = Instance.new("TextButton")
resetHydroButton.Size = UDim2.new(0, 102, 0, 27)
resetHydroButton.Position = UDim2.new(0, 120, 0, 198)
resetHydroButton.BackgroundColor3 = Color3.fromRGB(75, 58, 31)
resetHydroButton.Text = "RESET"
resetHydroButton.TextColor3 = Color3.fromRGB(255, 230, 180)
resetHydroButton.Font = Enum.Font.GothamBold
resetHydroButton.TextSize = 9
resetHydroButton.BorderSizePixel = 0
resetHydroButton.ZIndex = 26
resetHydroButton.Parent = hydroPanel
Instance.new("UICorner", resetHydroButton).CornerRadius = UDim.new(0, 6)
hydroUiConnections[#hydroUiConnections + 1] = resetHydroButton.MouseButton1Click:Connect(function()
    stopHydroControls("ПОДВЕСКА В НУЛЕ", true)
end)

local hydroPowerLabel = Instance.new("TextLabel")
hydroPowerLabel.Size = UDim2.new(1, -20, 0, 15)
hydroPowerLabel.Position = UDim2.new(0, 10, 0, 332)
hydroPowerLabel.BackgroundTransparency = 1
hydroPowerLabel.TextColor3 = Color3.fromRGB(205, 225, 226)
hydroPowerLabel.Font = Enum.Font.GothamBold
hydroPowerLabel.TextSize = 9
hydroPowerLabel.TextXAlignment = Enum.TextXAlignment.Left
hydroPowerLabel.ZIndex = 26
hydroPowerLabel.Parent = hydroPanel

local hydroPowerTrack = Instance.new("TextButton")
hydroPowerTrack.Name = "HydroPowerSlider"
hydroPowerTrack.Size = UDim2.new(1, -20, 0, 8)
hydroPowerTrack.Position = UDim2.new(0, 10, 0, 353)
hydroPowerTrack.BackgroundColor3 = Color3.fromRGB(55, 67, 72)
hydroPowerTrack.BorderSizePixel = 0
hydroPowerTrack.Text = ""
hydroPowerTrack.AutoButtonColor = false
hydroPowerTrack.ZIndex = 26
hydroPowerTrack.Parent = hydroPanel
Instance.new("UICorner", hydroPowerTrack).CornerRadius = UDim.new(1, 0)

local hydroPowerFill = Instance.new("Frame")
hydroPowerFill.BackgroundColor3 = Color3.fromRGB(0, 205, 215)
hydroPowerFill.BorderSizePixel = 0
hydroPowerFill.ZIndex = 27
hydroPowerFill.Parent = hydroPowerTrack
Instance.new("UICorner", hydroPowerFill).CornerRadius = UDim.new(1, 0)

local hydroPowerKnob = Instance.new("Frame")
hydroPowerKnob.Size = UDim2.new(0, 14, 0, 14)
hydroPowerKnob.AnchorPoint = Vector2.new(0.5, 0.5)
hydroPowerKnob.BackgroundColor3 = Color3.fromRGB(245, 250, 250)
hydroPowerKnob.BorderSizePixel = 0
hydroPowerKnob.ZIndex = 28
hydroPowerKnob.Parent = hydroPowerTrack
Instance.new("UICorner", hydroPowerKnob).CornerRadius = UDim.new(1, 0)

local function refreshHydroPowerUI()
    local alpha = math.clamp((hydroPower - 0.75) / 0.75, 0, 1)
    hydroPowerFill.Size = UDim2.new(alpha, 0, 1, 0)
    hydroPowerKnob.Position = UDim2.new(alpha, 0, 0.5, 0)
    hydroPowerLabel.Text = "HYDRO POWER: " .. tostring(math.floor(hydroPower * 100 + 0.5)) .. "%"
end
refreshHydroPowerUI()

local hydroPowerDragging = false
local function setHydroPowerFromX(x)
    local width = hydroPowerTrack.AbsoluteSize.X
    if width <= 0 then return end
    local alpha = math.clamp((x - hydroPowerTrack.AbsolutePosition.X) / width, 0, 1)
    hydroPower = 0.75 + alpha * 0.75
    refreshHydroPowerUI()
end

local function beginHydroPowerDrag(input)
    if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
        hydroPowerDragging = true
        setHydroPowerFromX(input.Position.X)
    end
end

hydroUiConnections[#hydroUiConnections + 1] = hydroPowerTrack.InputBegan:Connect(beginHydroPowerDrag)
hydroUiConnections[#hydroUiConnections + 1] = hydroPowerKnob.InputBegan:Connect(beginHydroPowerDrag)
hydroUiConnections[#hydroUiConnections + 1] = UIS.InputChanged:Connect(function(input)
    if hydroPowerDragging and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
        setHydroPowerFromX(input.Position.X)
    end
end)
hydroUiConnections[#hydroUiConnections + 1] = UIS.InputEnded:Connect(function(input)
    if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
        hydroPowerDragging = false
    end
end)

local hydroHint = Instance.new("TextLabel")
hydroHint.Size = UDim2.new(1, -20, 0, 18)
hydroHint.Position = UDim2.new(0, 10, 0, 373)
hydroHint.BackgroundTransparency = 1
hydroHint.Text = "СТОЯ • POWER 75–150% • RESET ДЛЯ СБРОСА"
hydroHint.TextColor3 = Color3.fromRGB(125, 145, 150)
hydroHint.Font = Enum.Font.Gotham
hydroHint.TextSize = 7
hydroHint.ZIndex = 26
hydroHint.Parent = hydroPanel

hydroUiConnections[#hydroUiConnections + 1] = hydroButton.MouseButton1Click:Connect(function()
    hydroPanel.Visible = not hydroPanel.Visible
    hydroButton.Text = hydroPanel.Visible and "HIDE" or "HYDRO"
end)
hydroUiConnections[#hydroUiConnections + 1] = hydroClose.MouseButton1Click:Connect(function()
    hydroPanel.Visible = false
    hydroButton.Text = "HYDRO"
end)

hydroHeartbeatConnection = RunService.Heartbeat:Connect(function()
    if not hydroMode or not hydroCar then return end
    local activeCar = getVehicle()
    local chassis = activeCar and getChassis(activeCar)
    if activeCar ~= hydroCar or not chassis then
        stopHydroControls("МАШИНА СМЕНИЛАСЬ", false)
        return
    end
    if chassis.AssemblyLinearVelocity.Magnitude > 1.5 or hydroHasConflictingMode() then
        stopHydroControls("АВТОСБРОС • МАШИНА ДВИЖЕТСЯ / ДРУГОЙ РЕЖИМ", true)
    end
end)

-- 7. ЗАВЕРШЕНИЕ И ОЧИСТКА
-- ==========================================
local stopEventConnection
local shuttingDown = false
local function shutdown(removeGui)
    if shuttingDown then return end
    shuttingDown = true

    if hydroMode then stopHydroControls("СКРИПТ ОСТАНОВЛЕН", false) end
    if hydroHeartbeatConnection then
        pcall(function() hydroHeartbeatConnection:Disconnect() end)
        hydroHeartbeatConnection = nil
    end
    for _, connection in ipairs(hydroUiConnections) do
        pcall(function() connection:Disconnect() end)
    end
    table.clear(hydroUiConnections)

    stopHydra()
    stopSway()
    stopLean()
    stopDrift()
    stopDrift2()
    stopWaveHop()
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