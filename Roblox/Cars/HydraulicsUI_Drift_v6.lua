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
local HYDRAULICS_BUILD = "SL-2027.01.02-HYDRA-AUDIT-FIX1"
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
local suspensionClearanceOwners = {}
local suspensionClearanceSavedOffset = nil
local applyingSuspensionClearance = false
local HYDRAULIC_EFFECT_CLEARANCE = -0.35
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
    -- Negative lowers, positive raises, zero restores stock.
    MIN_OFFSET = -1.20, -- wheel-clearance limit for the lowest preset
    MAX_OFFSET = 0.75,
    STEP = 0.05,
    LOWER_LIMIT_START = 0.45, -- progressively lower the bump stop on the way to FLOOR
    FLOOR_MIN_LENGTH = 0.75,  -- retain clearance so tires do not disappear into the fenders
}

local SUSPENSION_TUNING = {
    MIN_SCALE = 0.25,       -- 25% of stock
    MAX_SCALE = 2.50,       -- up to 250% of stock for firmer setups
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

local function getSuspensionTargetCar()
    -- Prefer the car whose springs are already being managed. This is important
    -- during exit/seat-change cleanup: clearance must be restored on the old car,
    -- not accidentally applied to the newly occupied vehicle.
    if suspensionCar and suspensionCar.Parent then
        return suspensionCar
    end

    local seatedCar = getVehicle()
    if seatedCar and seatedCar.Parent then
        return seatedCar
    end

    if currentCar and currentCar.Parent then
        return currentCar
    end

    return nil
end

-- Keep active vehicle effects when the local player leaves the seat,
-- but clear throttle and steering so stale input is never reused.
local function getLocalSeatInput(seat)
    local char = player.Character
    local hum = char and char:FindFirstChildOfClass("Humanoid")
    if not seat or not seat.Parent or not hum
        or hum.SeatPart ~= seat or seat.Occupant ~= hum then
        return 0, 0
    end
    return math.clamp(seat.SteerFloat, -1, 1), math.clamp(seat.ThrottleFloat, 0, 1)
end

local function restoreSuspensionState()
    for spring, settings in pairs(suspensionOriginalPhysics) do
        if spring and spring.Parent then
            pcall(function()
                spring.Stiffness = settings.Stiffness
                spring.Damping = settings.Damping
                if settings.MinLength ~= nil then
                    spring.MinLength = settings.MinLength
                end
                if settings.MaxLength ~= nil then
                    spring.MaxLength = settings.MaxLength
                end
                if settings.LimitsEnabled ~= nil then
                    spring.LimitsEnabled = settings.LimitsEnabled
                end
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
                Damping = spring.Damping,
                MinLength = spring.MinLength,
                MaxLength = spring.MaxLength,
                LimitsEnabled = spring.LimitsEnabled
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
                local stock = suspensionOriginalPhysics[spring]
                pcall(function()
                    -- The measured car has LimitsEnabled=true and MinLength=0.95.
                    -- Ease the compression limit down only as the ride-height slider
                    -- enters the extreme-lowering range; restore stock limits at neutral.
                    if stock and stock.MinLength ~= nil and stock.MaxLength ~= nil then
                        local lowering = math.clamp(
                            (math.abs(math.min(selectedSuspensionOffset, 0)) - SUSPENSION.LOWER_LIMIT_START)
                                / (math.abs(SUSPENSION.MIN_OFFSET) - SUSPENSION.LOWER_LIMIT_START),
                            0,
                            1
                        )
                        spring.MinLength = math.clamp(
                            stock.MinLength + (SUSPENSION.FLOOR_MIN_LENGTH - stock.MinLength) * lowering,
                            0.1,
                            stock.MaxLength
                        )
                        spring.MaxLength = stock.MaxLength
                        spring.LimitsEnabled = stock.LimitsEnabled or lowering > 0
                    end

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
            or (currentCar and currentCar.Parent and currentCar)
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
    if next(suspensionClearanceOwners) ~= nil and not applyingSuspensionClearance then
        suspensionClearanceSavedOffset = selectedSuspensionOffset
    end

    local car = getSuspensionTargetCar()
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

local function acquireSuspensionClearance(owner)
    if suspensionClearanceOwners[owner] then return end

    local isFirstOwner = next(suspensionClearanceOwners) == nil
    suspensionClearanceOwners[owner] = true

    if isFirstOwner then
        suspensionClearanceSavedOffset = selectedSuspensionOffset
        if selectedSuspensionOffset < HYDRAULIC_EFFECT_CLEARANCE then
            applyingSuspensionClearance = true
            setSuspensionOffset(HYDRAULIC_EFFECT_CLEARANCE)
            applyingSuspensionClearance = false
        end
    end
end

local function releaseSuspensionClearance(owner)
    if not suspensionClearanceOwners[owner] then return end
    suspensionClearanceOwners[owner] = nil

    if next(suspensionClearanceOwners) == nil then
        local restoreOffset = suspensionClearanceSavedOffset
        suspensionClearanceSavedOffset = nil
        if restoreOffset ~= nil and math.abs(selectedSuspensionOffset - restoreOffset) > 0.001 then
            applyingSuspensionClearance = true
            setSuspensionOffset(restoreOffset)
            applyingSuspensionClearance = false
        end
    end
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
    hydraCar = nil
    releaseSuspensionClearance("hydra")
    updateButtons()
end

local function stopSway()
    isSwayOn = false; safeCancel(swayCoroutine); swayCoroutine = nil
    if swayCar then cleanTune(swayCar, "Tune_Sway") end
    swayCar = nil
    releaseSuspensionClearance("sway")
    updateButtons()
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
    leanCar = nil
    releaseSuspensionClearance("lean")
    updateButtons()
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
    releaseSuspensionClearance("wavehop")
    updateButtons()
end

local function toggleWaveHop()
    local car = getVehicle()
    if isWaveHopOn and (not car or waveHopCar == car) then
        stopWaveHop()
        return
    end
    if not car then
        warn("[HydraulicsUI] Сначала сядь на водительское место.")
        return
    end
    if isWaveHopOn and waveHopCar ~= car then stopWaveHop() end
    if isWaveHopOn then stopWaveHop(); return end
    if not prepareSuspensionState(car) then
        warn("[HydraulicsUI] Не найдены пружины Wheels.RL/RR/FL/FR.Spring.")
        return
    end

    acquireSuspensionClearance("wavehop")
    isWaveHopOn = true
    waveHopCar = car
    updateButtons()

    waveHopCoroutine = task.spawn(function()
        local ok, err = pcall(function()
        while isWaveHopOn do
            if not waveHopCar or not waveHopCar.Parent or suspensionCar ~= waveHopCar then break end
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
        end)
        if not ok then warn("[HydraulicsUI] WaveHop error: " .. tostring(err)) end
        for spring in pairs(suspensionPulses) do suspensionPulses[spring] = 0 end
        applySuspensionSettings()
        isWaveHopOn = false
        waveHopCar = nil
        waveHopCoroutine = nil
        releaseSuspensionClearance("wavehop")
        updateButtons()
    end)
end

-- 4.1 ПОДПРЫГИВАНИЯ
local function toggleHydra()
    local car = getVehicle()
    if isHydraOn and (not car or hydraCar == car) then
        stopHydra()
        return
    end
    if not car then
        warn("[HydraulicsUI] Сначала сядь на водительское место.")
        return
    end
    local chassis = getChassis(car)
    if not chassis then warn("[HydraulicsUI] Не удалось определить основную сборку машины."); return end

    if isHydraOn and hydraCar ~= car then stopHydra() end
    if isHydraOn then stopHydra(); return end

    if isDriftOn then stopDrift() end
    if isDrift2On then stopDrift2() end
    acquireSuspensionClearance("hydra")
    isHydraOn = true; hydraCar = car; updateButtons()

    hydraCoroutine = task.spawn(function()
        local ok, err = pcall(function()
        while isHydraOn do
            local v = hydraCar; if not v or not v.Parent then isHydraOn = false; break end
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
        end)
        if not ok then warn("[HydraulicsUI] Hydra error: " .. tostring(err)) end
        if hydraCar then cleanTune(hydraCar, "Tune_Hydra") end
        isHydraOn = false; hydraCar = nil; hydraCoroutine = nil
        releaseSuspensionClearance("hydra")
        updateButtons()
    end)
end

-- 4.2 ПОКАЧИВАНИЯ (симметричные, мягкие, с feedforward)
-- Физика: BodyAngularVelocity = LookVector * angVel
--         Положительный angVel → УМЕНЬШЕНИЕ roll → dφ/dt = -angVel
-- Значит для отслеживания φ*(t): angVel = -φ*'(t) + Kp*(φ - φ*)
local function toggleSway()
    local car = getVehicle()
    if isSwayOn and (not car or swayCar == car) then
        stopSway()
        return
    end
    if not car then
        warn("[HydraulicsUI] Сначала сядь на водительское место.")
        return
    end
    local chassis = getChassis(car)
    if not chassis then warn("[HydraulicsUI] Не удалось определить основную сборку машины."); return end

    if isSwayOn and swayCar ~= car then stopSway() end
    if isSwayOn then stopSway(); return end
    if isLeanOn then stopLean() end

    if isDriftOn then stopDrift() end
    if isDrift2On then stopDrift2() end
    acquireSuspensionClearance("sway")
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
        local ok, err = pcall(function()
        while isSwayOn do
            local v = swayCar; if not v or not v.Parent or not bav.Parent then isSwayOn = false; break end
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
        end)
        if not ok then warn("[HydraulicsUI] Sway error: " .. tostring(err)) end
        if bav and bav.Parent then bav:Destroy() end
        isSwayOn = false; swayCar = nil; swayCoroutine = nil
        releaseSuspensionClearance("sway")
        updateButtons()
    end)
end

-- 4.3 ФИКСАЦИЯ НАКЛОНА (реальная, мягкая)
-- 4.4 DRIFT MODE
-- Stock suspension is left untouched. A bounded forward VectorForce improves launch
-- and a slightly stronger yaw assist makes steering response sharper.
local function toggleDrift()
    local car = getVehicle()
    if isDriftOn and (not car or driftCar == car) then
        stopDrift()
        return
    end
    if not car then
        warn("[HydraulicsUI] Сначала сядь на водительское место.")
        return
    end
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
        local ok, err = pcall(function()
        while isDriftOn do
            if not driftCar or not driftCar.Parent or not chassis.Parent or not seat.Parent then
                break
            end

            local now = os.clock()
            local dt = math.clamp(now - lastUpdate, 0, 0.1)
            lastUpdate = now

            local targetSteer, throttle = getLocalSeatInput(seat)
            if math.abs(targetSteer) < 0.025 then targetSteer = 0 end
            local blend = 1 - math.exp(-DRIFT.STEER_RESPONSE * dt)
            smoothedSteer += (targetSteer - smoothedSteer) * blend

            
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
        end)
        if not ok then warn("[HydraulicsUI] Drift error: " .. tostring(err)) end

        if boost and boost.Parent then boost:Destroy() end
        if yaw and yaw.Parent then yaw:Destroy() end
        if attachment and attachment.Parent then attachment:Destroy() end
        restoreDriftVehicleTune(driftCar)
        isDriftOn = false
        driftCar = nil
        driftCoroutine = nil
        updateButtons()
    end)
end


-- 4.4.1 DRIFT MODE 2: doubled yaw assist + soft suspension
local function toggleDrift2()
    local car = getVehicle()
    if isDrift2On and (not car or drift2Car == car) then
        stopDrift2()
        return
    end
    if not car then
        warn("[HydraulicsUI] Сначала сядь на водительское место.")
        return
    end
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
        local ok, err = pcall(function()
        while isDrift2On do
            if not drift2Car or not drift2Car.Parent or not chassis.Parent or not seat.Parent then
                break
            end

            local now = os.clock()
            local dt = math.clamp(now - lastUpdate, 0, 0.1)
            lastUpdate = now

            local targetSteer, throttle = getLocalSeatInput(seat)
            if math.abs(targetSteer) < 0.025 then targetSteer = 0 end
            local blend = 1 - math.exp(-DRIFT2.STEER_RESPONSE * dt)
            local blendedSteer = smoothedSteer + (targetSteer - smoothedSteer) * blend
            local maxSteerStep = DRIFT2.STEER_RATE_LIMIT * dt
            smoothedSteer += math.clamp(
                blendedSteer - smoothedSteer,
                -maxSteerStep,
                maxSteerStep
            )

            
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
        end)
        if not ok then warn("[HydraulicsUI] Drift2 error: " .. tostring(err)) end

        if boost and boost.Parent then boost:Destroy() end
        if yaw and yaw.Parent then yaw:Destroy() end
        if attachment and attachment.Parent then attachment:Destroy() end
        restoreDriftVehicleTune(drift2Car)
        isDrift2On = false
        drift2Car = nil
        drift2Coroutine = nil
        updateButtons()
    end)
end

local function toggleLean()
    local car = getVehicle()
    if isLeanOn and (not car or leanCar == car) then
        stopLean()
        return
    end
    if not car then
        warn("[HydraulicsUI] Сначала сядь на водительское место.")
        return
    end
    local chassis = getChassis(car)
    if not chassis then warn("[HydraulicsUI] Не удалось определить основную сборку машины."); return end

    if isLeanOn and leanCar ~= car then stopLean() end
    if isLeanOn then stopLean(); return end
    if isSwayOn then stopSway() end

    if isDriftOn then stopDrift() end
    if isDrift2On then stopDrift2() end
    acquireSuspensionClearance("lean")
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
        local ok, err = pcall(function()
        while isLeanOn do
            local v = leanCar; if not v or not v.Parent or not bav.Parent then isLeanOn = false; break end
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
        end)
        if not ok then warn("[HydraulicsUI] Lean error: " .. tostring(err)) end
        if bav and bav.Parent then bav:Destroy() end
        isLeanOn = false; leanCar = nil; leanCoroutine = nil
        releaseSuspensionClearance("lean")
        updateButtons()
    end)
end

-- ==========================================
-- 5. АВТО-СБРОС ПРИ СМЕНЕ МАШИНЫ
-- ==========================================
local heartbeatConnection = RunService.Heartbeat:Connect(function()
    local v = getVehicle()

    -- Getting out of the seat is not a vehicle change.
    -- Keep this car's ride height, tuning and active effects applied until
    -- the player enters another car or the current car is actually removed.
    local trackedCarRemoved = currentCar ~= nil and currentCar.Parent == nil
    local enteredDifferentCar = v ~= nil and v ~= currentCar

    if enteredDifferentCar or trackedCarRemoved then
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

local function createPresetButton(text, x, callback, y)
    local button = Instance.new("TextButton")
    button.Size = UDim2.new(0, 40, 0, 22)
    button.Position = UDim2.new(0, x, 0, y or 416)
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
createPresetButton("STOCK", 51, function() applySuspensionPreset(1.00, 1.00) end)
createPresetButton("SPORT", 94, function() applySuspensionPreset(1.45, 1.25) end)
createPresetButton("SLAM", 137, function()
    setSuspensionOffset(-0.90)
    applySuspensionPreset(2.30, 2.10)
end)
createPresetButton("FLOOR", 8, function()
    setSuspensionOffset(-1.20)
    applySuspensionPreset(2.20, 1.85)
end, 442)

local isMenuOpen = false
local function toggleMenu()
    isMenuOpen = not isMenuOpen
    local targetSize = isMenuOpen and UDim2.new(0, 180, 0, 474) or UDim2.new(0, 0, 0, 0)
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
-- FARM MENU: replaces only the former second (Hydro Controls) panel.
-- The original first suspension/drift menu above this section is left intact.
local farmUiConnections = {}
local farmHeartbeatConnection = nil
local farmButton, farmPanel, farmStatus
local farmWalkButton, farmJumpButton, farmFlyButton, farmSwimButton
local farmWalkBindButton, farmJumpBindButton, farmFlyBindButton, farmSwimBindButton
local farmWalkEnabled, farmJumpEnabled, farmFlyEnabled, farmSwimEnabled = false, false, false, false
local farmWalkSpeed, farmJumpPower, farmFlySpeed, farmSwimSpeed = 48, 110, 70, 42
local farmJumpBoost = 42
local farmImpulseAccumulator = 0
local FARM_PUSH_INTERVAL = 0.10
local FARM_PUSH_GAIN = 0.18
local FARM_PUSH_MAX_DELTA_V = 4.5
local FARM_PUSH_BACK_OFFSET = 0.65
local FARM_PUSH_DOWN_OFFSET = 0.35
local farmBindings = {
    walk = Enum.KeyCode.F6,
    jump = Enum.KeyCode.F7,
    fly = Enum.KeyCode.F8,
    swim = Enum.KeyCode.F9,
}
local farmWaitingBind = nil
local farmHumanoid, farmRoot = nil, nil
local farmOriginals = nil
local farmFlyVelocity, farmFlyGyro = nil, nil
local farmSwimVelocity, farmSwimGyro = nil, nil
local farmSwimCurrentVelocity = Vector3.zero
local FARM_SWIM_ACCELERATION = 2.8
local farmJumpConnection = nil

local function setFarmStatus(message)
    if farmStatus and farmStatus.Parent then
        farmStatus.Text = message
    end
end

local function farmRefreshButtons()
    local function paint(button, label, enabled)
        if not button then return end
        button.Text = label .. (enabled and "  •  ВКЛ" or "  •  ВЫКЛ")
        button.BackgroundColor3 = enabled
            and Color3.fromRGB(0, 115, 126)
            or Color3.fromRGB(34, 46, 51)
        button.TextColor3 = Color3.fromRGB(235, 245, 245)
    end
    paint(farmWalkButton, "ТОЛЧКИ СЗАДИ", farmWalkEnabled)
    paint(farmJumpButton, "ДЛИННЫЙ ПРЫЖОК", farmJumpEnabled)
    paint(farmFlyButton, "FLY", farmFlyEnabled)
    paint(farmSwimButton, "SWIM", farmSwimEnabled)
end

local function farmUpdateBindLabels()
    if not farmPanel then return end
    for _, item in ipairs({
        {name = "walk", button = farmWalkBindButton},
        {name = "jump", button = farmJumpBindButton},
        {name = "fly", button = farmFlyBindButton},
        {name = "swim", button = farmSwimBindButton},
    }) do
        if item.button then
            item.button.Text = farmWaitingBind == item.name
                and "НАЖМИ..."
                or farmBindings[item.name].Name
        end
    end
end

local function restoreFarmHumanoid()
    if farmHumanoid and farmOriginals then
        pcall(function()
            farmHumanoid.WalkSpeed = farmOriginals.WalkSpeed
            farmHumanoid.UseJumpPower = farmOriginals.UseJumpPower
            farmHumanoid.JumpPower = farmOriginals.JumpPower
            farmHumanoid.JumpHeight = farmOriginals.JumpHeight
            farmHumanoid.AutoRotate = farmOriginals.AutoRotate
        end)
    end
    farmOriginals = nil
end

local function removeFarmFlyObjects()
    if farmFlyVelocity then
        pcall(function() farmFlyVelocity:Destroy() end)
        farmFlyVelocity = nil
    end
    if farmFlyGyro then
        pcall(function() farmFlyGyro:Destroy() end)
        farmFlyGyro = nil
    end
    if farmHumanoid and farmOriginals then
        pcall(function() farmHumanoid.AutoRotate = farmOriginals.AutoRotate end)
    end
end

local function detachFarmJumpBoost()
    if farmJumpConnection then
        pcall(function() farmJumpConnection:Disconnect() end)
        farmJumpConnection = nil
    end
end

local function applyFarmWalk()
    -- Impulse mode intentionally keeps the character's normal WalkSpeed.
    if farmHumanoid and farmHumanoid.Parent and farmOriginals then
        pcall(function()
            farmHumanoid.WalkSpeed = farmOriginals.WalkSpeed
        end)
    end
end

local function applyFarmJump()
    if not farmHumanoid or not farmHumanoid.Parent then return end
    if farmJumpEnabled then
        pcall(function()
            farmHumanoid.UseJumpPower = true
            farmHumanoid.JumpPower = farmJumpPower
        end)
        if not farmJumpConnection then
            farmJumpConnection = farmHumanoid.Jumping:Connect(function(active)
                if not active or not farmJumpEnabled then return end
                local root = farmRoot
                if not root or not root.Parent then return end
                task.defer(function()
                    if not farmJumpEnabled or farmRoot ~= root or not root.Parent then return end
                    local camera = workspace.CurrentCamera
                    local forward = camera and camera.CFrame.LookVector or root.CFrame.LookVector
                    local flat = Vector3.new(forward.X, 0, forward.Z)
                    if flat.Magnitude < 0.05 then
                        local look = root.CFrame.LookVector
                        flat = Vector3.new(look.X, 0, look.Z)
                    end
                    if flat.Magnitude > 0.05 then
                        local velocity = root.AssemblyLinearVelocity
                        local push = flat.Unit * farmJumpBoost
                        root.AssemblyLinearVelocity = Vector3.new(
                            velocity.X + push.X,
                            math.max(velocity.Y, farmJumpPower * 0.42),
                            velocity.Z + push.Z
                        )
                    end
                end)
            end)
        end
    else
        detachFarmJumpBoost()
        if farmOriginals then
            pcall(function()
                farmHumanoid.UseJumpPower = farmOriginals.UseJumpPower
                farmHumanoid.JumpPower = farmOriginals.JumpPower
                farmHumanoid.JumpHeight = farmOriginals.JumpHeight
            end)
        end
    end
end

local function startFarmFly()
    if not farmHumanoid or not farmRoot or not farmRoot.Parent then return false end
    if farmFlyVelocity and farmFlyVelocity.Parent == farmRoot then return true end
    removeFarmFlyObjects()

    local velocity = Instance.new("BodyVelocity")
    velocity.Name = "Farm_FlyVelocity"
    velocity.MaxForce = Vector3.new(1000000000, 1000000000, 1000000000)
    velocity.P = 18000
    velocity.Velocity = Vector3.new(0, 0, 0)
    velocity.Parent = farmRoot

    local gyro = Instance.new("BodyGyro")
    gyro.Name = "Farm_FlyGyro"
    gyro.MaxTorque = Vector3.new(1000000000, 1000000000, 1000000000)
    gyro.P = 16000
    gyro.D = 700
    gyro.CFrame = farmRoot.CFrame
    gyro.Parent = farmRoot

    farmFlyVelocity = velocity
    farmFlyGyro = gyro
    if farmOriginals then
        pcall(function() farmHumanoid.AutoRotate = false end)
    end
    return true
end

local function stopFarmFly()
    removeFarmFlyObjects()
end

local function removeFarmSwimObjects()
    if farmSwimVelocity then
        pcall(function() farmSwimVelocity:Destroy() end)
        farmSwimVelocity = nil
    end
    if farmSwimGyro then
        pcall(function() farmSwimGyro:Destroy() end)
        farmSwimGyro = nil
    end
    farmSwimCurrentVelocity = Vector3.zero
    if farmHumanoid and farmOriginals then
        pcall(function() farmHumanoid.AutoRotate = farmOriginals.AutoRotate end)
    end
end

local function startFarmSwim()
    if not farmHumanoid or not farmRoot or not farmRoot.Parent then return false end
    if farmSwimVelocity and farmSwimVelocity.Parent == farmRoot then return true end
    removeFarmSwimObjects()

    local velocity = Instance.new("BodyVelocity")
    velocity.Name = "Farm_SwimVelocity"
    velocity.MaxForce = Vector3.new(1000000000, 1000000000, 1000000000)
    velocity.P = 7000
    velocity.Velocity = farmRoot.AssemblyLinearVelocity
    velocity.Parent = farmRoot

    local gyro = Instance.new("BodyGyro")
    gyro.Name = "Farm_SwimGyro"
    gyro.MaxTorque = Vector3.new(1000000000, 1000000000, 1000000000)
    gyro.P = 7000
    gyro.D = 550
    gyro.CFrame = farmRoot.CFrame
    gyro.Parent = farmRoot

    farmSwimVelocity = velocity
    farmSwimGyro = gyro
    farmSwimCurrentVelocity = farmRoot.AssemblyLinearVelocity
    if farmOriginals then
        pcall(function() farmHumanoid.AutoRotate = false end)
    end
    return true
end

local function stopFarmSwim()
    removeFarmSwimObjects()
end

local function ensureFarmCharacter()
    local character = player.Character
    local humanoid = character and character:FindFirstChildOfClass("Humanoid")
    local root = character and character:FindFirstChild("HumanoidRootPart")
    if not humanoid or not root or not root:IsA("BasePart") then return false end

    if humanoid ~= farmHumanoid then
        removeFarmFlyObjects()
        removeFarmSwimObjects()
        detachFarmJumpBoost()
        restoreFarmHumanoid()
        farmHumanoid = humanoid
        farmRoot = root
        farmOriginals = {
            WalkSpeed = humanoid.WalkSpeed,
            UseJumpPower = humanoid.UseJumpPower,
            JumpPower = humanoid.JumpPower,
            JumpHeight = humanoid.JumpHeight,
            AutoRotate = humanoid.AutoRotate,
        }
        applyFarmWalk()
        applyFarmJump()
        if farmFlyEnabled then startFarmFly() end
        if farmSwimEnabled then startFarmSwim() end
    elseif root ~= farmRoot then
        stopFarmFly()
        stopFarmSwim()
        farmRoot = root
        if farmFlyEnabled then startFarmFly() end
        if farmSwimEnabled then startFarmSwim() end
    end
    return true
end

local function setFarmWalk(enabled)
    farmWalkEnabled = enabled
    farmImpulseAccumulator = 0
    if enabled and not ensureFarmCharacter() then
        farmWalkEnabled = false
        setFarmStatus("НЕ НАЙДЕН ПЕРСОНАЖ")
    else
        applyFarmWalk()
        if not enabled and farmHumanoid and farmOriginals then
            pcall(function() farmHumanoid.WalkSpeed = farmOriginals.WalkSpeed end)
        end
    end
    farmRefreshButtons()
end

local function setFarmJump(enabled)
    farmJumpEnabled = enabled
    if enabled and not ensureFarmCharacter() then
        farmJumpEnabled = false
        setFarmStatus("НЕ НАЙДЕН ПЕРСОНАЖ")
    else
        applyFarmJump()
    end
    farmRefreshButtons()
end

local function setFarmFly(enabled)
    farmFlyEnabled = enabled
    if enabled and farmSwimEnabled then
        farmSwimEnabled = false
        stopFarmSwim()
    end
    if enabled then
        if not ensureFarmCharacter() or not startFarmFly() then
            farmFlyEnabled = false
            setFarmStatus("FLY НЕ ЗАПУСТИЛСЯ")
        else
            setFarmStatus("FLY ВКЛ • WASD / SPACE / CTRL")
        end
    else
        stopFarmFly()
    end
    farmRefreshButtons()
end

local function toggleFarmWalk()
    setFarmWalk(not farmWalkEnabled)
end
local function toggleFarmJump()
    setFarmJump(not farmJumpEnabled)
end
local function toggleFarmFly()
    setFarmFly(not farmFlyEnabled)
end

local function setFarmSwim(enabled)
    farmSwimEnabled = enabled
    if enabled and farmFlyEnabled then
        farmFlyEnabled = false
        stopFarmFly()
    end
    if enabled then
        if not ensureFarmCharacter() or not startFarmSwim() then
            farmSwimEnabled = false
            setFarmStatus("SWIM НЕ ЗАПУСТИЛСЯ")
        else
            setFarmStatus("SWIM ВКЛ • WASD / SPACE / CTRL")
        end
    else
        stopFarmSwim()
    end
    farmRefreshButtons()
end

local function toggleFarmSwim()
    setFarmSwim(not farmSwimEnabled)
end

-- Repeated forward impulses are applied behind and slightly below the root.
-- The target slider controls the desired horizontal speed; Humanoid.WalkSpeed stays stock.
local function applyFarmWalkImpulse(deltaTime)
    if not farmWalkEnabled or not farmHumanoid or not farmRoot then return end
    if not farmHumanoid.Parent or not farmRoot.Parent then return end

    farmImpulseAccumulator += deltaTime
    if farmImpulseAccumulator < FARM_PUSH_INTERVAL then return end
    farmImpulseAccumulator = 0

    if farmHumanoid.Health <= 0 or farmHumanoid.FloorMaterial == Enum.Material.Air then
        return
    end

    local moveDirection = farmHumanoid.MoveDirection
    local direction = Vector3.new(moveDirection.X, 0, moveDirection.Z)
    if direction.Magnitude < 0.1 then return end
    direction = direction.Unit

    local velocity = farmRoot.AssemblyLinearVelocity
    local horizontalVelocity = Vector3.new(velocity.X, 0, velocity.Z)
    local currentForwardSpeed = horizontalVelocity:Dot(direction)
    local targetSpeed = math.clamp(farmWalkSpeed, 16, 120)
    local speedDifference = targetSpeed - currentForwardSpeed

    if speedDifference <= 0.15 then return end

    local deltaVelocity = math.min(
        speedDifference * FARM_PUSH_GAIN,
        FARM_PUSH_MAX_DELTA_V
    )
    if deltaVelocity <= 0 then return end

    local mass = farmRoot.AssemblyMass
    if not mass or mass <= 0 then return end

    local impulse = direction * (mass * deltaVelocity)
    local pushPosition = farmRoot.Position
        - direction * FARM_PUSH_BACK_OFFSET
        - Vector3.new(0, FARM_PUSH_DOWN_OFFSET, 0)

    pcall(function()
        farmRoot:ApplyImpulseAtPosition(impulse, pushPosition)
    end)
end

local function stopFarmMovement()
    farmWalkEnabled = false
    farmJumpEnabled = false
    farmFlyEnabled = false
    farmSwimEnabled = false
    farmImpulseAccumulator = 0
    stopFarmFly()
    stopFarmSwim()
    detachFarmJumpBoost()
    restoreFarmHumanoid()
    farmHumanoid = nil
    farmRoot = nil
    farmWaitingBind = nil
    farmRefreshButtons()
end

-- Toggle chip: occupies the same place as the former HYDRO button.
farmButton = Instance.new("TextButton")
farmButton.Name = "FarmMenuToggle"
farmButton.Size = UDim2.new(0, 46, 0, 35)
farmButton.Position = UDim2.new(0, 20, 0.5, 43)
farmButton.BackgroundColor3 = Color3.fromRGB(18, 30, 35)
farmButton.Text = "FARM"
farmButton.TextColor3 = Color3.fromRGB(85, 235, 170)
farmButton.Font = Enum.Font.GothamBold
farmButton.TextSize = 9
farmButton.BorderSizePixel = 0
farmButton.ZIndex = 25
farmButton.Parent = ScreenGui
Instance.new("UICorner", farmButton).CornerRadius = UDim.new(0, 8)
local farmButtonStroke = Instance.new("UIStroke")
farmButtonStroke.Color = Color3.fromRGB(30, 210, 145)
farmButtonStroke.Transparency = 0.2
farmButtonStroke.Thickness = 1
farmButtonStroke.Parent = farmButton

farmPanel = Instance.new("Frame")
farmPanel.Name = "FarmMenuPanel"
farmPanel.Size = UDim2.new(0, 246, 0, 455)
farmPanel.Position = UDim2.new(0, 250, 0.5, -227.5)
farmPanel.BackgroundColor3 = Color3.fromRGB(15, 21, 25)
farmPanel.BorderSizePixel = 0
farmPanel.Visible = false
farmPanel.ZIndex = 25
farmPanel.Parent = ScreenGui
Instance.new("UICorner", farmPanel).CornerRadius = UDim.new(0, 10)
local farmPanelStroke = Instance.new("UIStroke")
farmPanelStroke.Color = Color3.fromRGB(30, 210, 145)
farmPanelStroke.Transparency = 0.22
farmPanelStroke.Thickness = 1
farmPanelStroke.Parent = farmPanel

local farmTitle = Instance.new("TextLabel")
farmTitle.Size = UDim2.new(1, -48, 0, 23)
farmTitle.Position = UDim2.new(0, 10, 0, 7)
farmTitle.BackgroundTransparency = 1
farmTitle.Text = "FARM MENU"
farmTitle.TextColor3 = Color3.fromRGB(130, 245, 190)
farmTitle.Font = Enum.Font.GothamBold
farmTitle.TextSize = 13
farmTitle.TextXAlignment = Enum.TextXAlignment.Left
farmTitle.ZIndex = 26
farmTitle.Parent = farmPanel

local farmClose = Instance.new("TextButton")
farmClose.Size = UDim2.new(0, 27, 0, 23)
farmClose.Position = UDim2.new(1, -36, 0, 7)
farmClose.BackgroundColor3 = Color3.fromRGB(55, 39, 39)
farmClose.Text = "×"
farmClose.TextColor3 = Color3.fromRGB(255, 225, 225)
farmClose.Font = Enum.Font.GothamBold
farmClose.TextSize = 17
farmClose.BorderSizePixel = 0
farmClose.ZIndex = 27
farmClose.Parent = farmPanel
Instance.new("UICorner", farmClose).CornerRadius = UDim.new(0, 5)

farmStatus = Instance.new("TextLabel")
farmStatus.Size = UDim2.new(1, -20, 0, 24)
farmStatus.Position = UDim2.new(0, 10, 0, 35)
farmStatus.BackgroundColor3 = Color3.fromRGB(25, 34, 38)
farmStatus.Text = "ГОТОВ • F6 / F7 / F8 / F9"
farmStatus.TextColor3 = Color3.fromRGB(205, 225, 215)
farmStatus.Font = Enum.Font.GothamBold
farmStatus.TextSize = 9
farmStatus.BorderSizePixel = 0
farmStatus.ZIndex = 26
farmStatus.Parent = farmPanel
Instance.new("UICorner", farmStatus).CornerRadius = UDim.new(0, 5)

local function createFarmToggle(text, y)
    local button = Instance.new("TextButton")
    button.Size = UDim2.new(0, 158, 0, 29)
    button.Position = UDim2.new(0, 10, 0, y)
    button.BackgroundColor3 = Color3.fromRGB(34, 46, 51)
    button.Text = text
    button.TextColor3 = Color3.fromRGB(225, 235, 235)
    button.Font = Enum.Font.GothamBold
    button.TextSize = 9
    button.BorderSizePixel = 0
    button.ZIndex = 26
    button.Parent = farmPanel
    Instance.new("UICorner", button).CornerRadius = UDim.new(0, 6)
    return button
end

local function createFarmBindButton(y, bindName)
    local button = Instance.new("TextButton")
    button.Size = UDim2.new(0, 65, 0, 29)
    button.Position = UDim2.new(1, -75, 0, y)
    button.BackgroundColor3 = Color3.fromRGB(42, 55, 48)
    button.Text = farmBindings[bindName].Name
    button.TextColor3 = Color3.fromRGB(170, 245, 195)
    button.Font = Enum.Font.GothamBold
    button.TextSize = 9
    button.BorderSizePixel = 0
    button.ZIndex = 26
    button.Parent = farmPanel
    Instance.new("UICorner", button).CornerRadius = UDim.new(0, 6)
    farmUiConnections[#farmUiConnections + 1] = button.MouseButton1Click:Connect(function()
        farmWaitingBind = bindName
        setFarmStatus("НАЖМИ НОВУЮ КЛАВИШУ")
        farmUpdateBindLabels()
    end)
    return button
end

farmWalkButton = createFarmToggle("ТОЛЧКИ СЗАДИ", 68)
farmWalkBindButton = createFarmBindButton(68, "walk")
farmJumpButton = createFarmToggle("ДЛИННЫЙ ПРЫЖОК", 103)
farmJumpBindButton = createFarmBindButton(103, "jump")
farmFlyButton = createFarmToggle("FLY", 138)
farmFlyBindButton = createFarmBindButton(138, "fly")
farmSwimButton = createFarmToggle("SWIM", 173)
farmSwimBindButton = createFarmBindButton(173, "swim")

farmUiConnections[#farmUiConnections + 1] = farmWalkButton.MouseButton1Click:Connect(toggleFarmWalk)
farmUiConnections[#farmUiConnections + 1] = farmJumpButton.MouseButton1Click:Connect(toggleFarmJump)
farmUiConnections[#farmUiConnections + 1] = farmFlyButton.MouseButton1Click:Connect(toggleFarmFly)
farmUiConnections[#farmUiConnections + 1] = farmSwimButton.MouseButton1Click:Connect(toggleFarmSwim)

local function createFarmSlider(labelText, y, minimum, maximum, getter, setter)
    local label = Instance.new("TextLabel")
    label.Size = UDim2.new(1, -20, 0, 15)
    label.Position = UDim2.new(0, 10, 0, y)
    label.BackgroundTransparency = 1
    label.TextColor3 = Color3.fromRGB(205, 225, 215)
    label.Font = Enum.Font.GothamBold
    label.TextSize = 9
    label.TextXAlignment = Enum.TextXAlignment.Left
    label.ZIndex = 26
    label.Parent = farmPanel

    local track = Instance.new("TextButton")
    track.Name = labelText:gsub("%s+", "") .. "Slider"
    track.Size = UDim2.new(1, -20, 0, 8)
    track.Position = UDim2.new(0, 10, 0, y + 20)
    track.BackgroundColor3 = Color3.fromRGB(55, 67, 62)
    track.BorderSizePixel = 0
    track.Text = ""
    track.AutoButtonColor = false
    track.ZIndex = 26
    track.Parent = farmPanel
    Instance.new("UICorner", track).CornerRadius = UDim.new(1, 0)

    local fill = Instance.new("Frame")
    fill.BackgroundColor3 = Color3.fromRGB(30, 210, 145)
    fill.BorderSizePixel = 0
    fill.ZIndex = 27
    fill.Parent = track
    Instance.new("UICorner", fill).CornerRadius = UDim.new(1, 0)

    local knob = Instance.new("Frame")
    knob.Size = UDim2.new(0, 14, 0, 14)
    knob.AnchorPoint = Vector2.new(0.5, 0.5)
    knob.BackgroundColor3 = Color3.fromRGB(245, 250, 245)
    knob.BorderSizePixel = 0
    knob.ZIndex = 28
    knob.Parent = track
    Instance.new("UICorner", knob).CornerRadius = UDim.new(1, 0)

    local function refresh()
        local value = getter()
        local alpha = math.clamp((value - minimum) / (maximum - minimum), 0, 1)
        label.Text = string.format("%s: %d", labelText, math.floor(value + 0.5))
        fill.Size = UDim2.new(alpha, 0, 1, 0)
        knob.Position = UDim2.new(alpha, 0, 0.5, 0)
    end

    local dragging = false
    local function updateFromX(x)
        local width = track.AbsoluteSize.X
        if width <= 0 then return end
        local alpha = math.clamp((x - track.AbsolutePosition.X) / width, 0, 1)
        setter(minimum + alpha * (maximum - minimum))
        refresh()
    end
    local function beginDrag(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1
            or input.UserInputType == Enum.UserInputType.Touch then
            dragging = true
            updateFromX(input.Position.X)
        end
    end

    farmUiConnections[#farmUiConnections + 1] = track.InputBegan:Connect(beginDrag)
    farmUiConnections[#farmUiConnections + 1] = knob.InputBegan:Connect(beginDrag)
    farmUiConnections[#farmUiConnections + 1] = UIS.InputChanged:Connect(function(input)
        if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement
            or input.UserInputType == Enum.UserInputType.Touch) then
            updateFromX(input.Position.X)
        end
    end)
    farmUiConnections[#farmUiConnections + 1] = UIS.InputEnded:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1
            or input.UserInputType == Enum.UserInputType.Touch then
            dragging = false
        end
    end)
    refresh()
    return refresh
end

local refreshFarmWalkSlider = createFarmSlider(
    "ЦЕЛЬ СКОРОСТИ", 214, 16, 120,
    function() return farmWalkSpeed end,
    function(value)
        farmWalkSpeed = math.floor(value + 0.5)
        applyFarmWalk()
    end
)
local refreshFarmJumpSlider = createFarmSlider(
    "СИЛА ПРЫЖКА", 259, 50, 180,
    function() return farmJumpPower end,
    function(value)
        farmJumpPower = math.floor(value + 0.5)
        applyFarmJump()
    end
)
local refreshFarmFlySlider = createFarmSlider(
    "СКОРОСТЬ ПОЛЁТА", 304, 20, 160,
    function() return farmFlySpeed end,
    function(value) farmFlySpeed = math.floor(value + 0.5) end
)

local refreshFarmSwimSlider = createFarmSlider(
    "СКОРОСТЬ ПЛАВАНИЯ", 349, 10, 100,
    function() return farmSwimSpeed end,
    function(value) farmSwimSpeed = math.floor(value + 0.5) end
)

local farmReset = Instance.new("TextButton")
farmReset.Size = UDim2.new(1, -20, 0, 27)
farmReset.Position = UDim2.new(0, 10, 0, 394)
farmReset.BackgroundColor3 = Color3.fromRGB(65, 55, 33)
farmReset.Text = "СБРОСИТЬ FARM НАСТРОЙКИ"
farmReset.TextColor3 = Color3.fromRGB(255, 230, 185)
farmReset.Font = Enum.Font.GothamBold
farmReset.TextSize = 8
farmReset.BorderSizePixel = 0
farmReset.ZIndex = 26
farmReset.Parent = farmPanel
Instance.new("UICorner", farmReset).CornerRadius = UDim.new(0, 6)
farmUiConnections[#farmUiConnections + 1] = farmReset.MouseButton1Click:Connect(function()
    setFarmWalk(false)
    setFarmJump(false)
    setFarmFly(false)
    setFarmSwim(false)
    farmWalkSpeed, farmJumpPower, farmFlySpeed, farmSwimSpeed = 48, 110, 70, 42
    refreshFarmWalkSlider()
    refreshFarmJumpSlider()
    refreshFarmFlySlider()
    refreshFarmSwimSlider()
    setFarmStatus("НАСТРОЙКИ СБРОШЕНЫ")
end)

local farmHint = Instance.new("TextLabel")
farmHint.Size = UDim2.new(1, -20, 0, 19)
farmHint.Position = UDim2.new(0, 10, 0, 428)
farmHint.BackgroundTransparency = 1
farmHint.Text = "FLY / SWIM: WASD • SPACE ВВЕРХ • CTRL ВНИЗ"
farmHint.TextColor3 = Color3.fromRGB(125, 155, 140)
farmHint.Font = Enum.Font.Gotham
farmHint.TextSize = 8
farmHint.TextXAlignment = Enum.TextXAlignment.Center
farmHint.ZIndex = 26
farmHint.Parent = farmPanel

farmUiConnections[#farmUiConnections + 1] = farmButton.MouseButton1Click:Connect(function()
    farmPanel.Visible = not farmPanel.Visible
    farmButton.Text = farmPanel.Visible and "HIDE" or "FARM"
end)
farmUiConnections[#farmUiConnections + 1] = farmClose.MouseButton1Click:Connect(function()
    farmPanel.Visible = false
    farmButton.Text = "FARM"
end)

farmUiConnections[#farmUiConnections + 1] = UIS.InputBegan:Connect(function(input, gameProcessed)
    if input.UserInputType ~= Enum.UserInputType.Keyboard then return end

    if farmWaitingBind then
        if input.KeyCode ~= Enum.KeyCode.Unknown then
            local requestedKey = input.KeyCode
            local alreadyUsed = false
            for name, keyCode in pairs(farmBindings) do
                if name ~= farmWaitingBind and keyCode == requestedKey then
                    alreadyUsed = true
                    break
                end
            end

            if alreadyUsed then
                setFarmStatus("КЛАВИША УЖЕ ЗАНЯТА")
            else
                farmBindings[farmWaitingBind] = requestedKey
                farmWaitingBind = nil
                setFarmStatus("КЛАВИША НАЗНАЧЕНА")
            end
            farmUpdateBindLabels()
        end
        return
    end
    if gameProcessed then return end

    if input.KeyCode == farmBindings.walk then
        toggleFarmWalk()
    elseif input.KeyCode == farmBindings.jump then
        toggleFarmJump()
    elseif input.KeyCode == farmBindings.fly then
        toggleFarmFly()
    elseif input.KeyCode == farmBindings.swim then
        toggleFarmSwim()
    end
end)

farmHeartbeatConnection = RunService.Heartbeat:Connect(function(deltaTime)
    if farmWalkEnabled or farmJumpEnabled or farmFlyEnabled or farmSwimEnabled then
        if not ensureFarmCharacter() then return end
        if farmWalkEnabled then
            applyFarmWalkImpulse(deltaTime)
        end
        if farmJumpEnabled then
            pcall(function()
                farmHumanoid.UseJumpPower = true
                farmHumanoid.JumpPower = farmJumpPower
            end)
        end
    end

    if farmFlyEnabled and farmFlyVelocity and farmFlyGyro and farmRoot and farmRoot.Parent then
        local camera = workspace.CurrentCamera
        if not camera then return end

        local direction = Vector3.new(0, 0, 0)
        if UIS:IsKeyDown(Enum.KeyCode.W) then direction += camera.CFrame.LookVector end
        if UIS:IsKeyDown(Enum.KeyCode.S) then direction -= camera.CFrame.LookVector end
        if UIS:IsKeyDown(Enum.KeyCode.D) then direction += camera.CFrame.RightVector end
        if UIS:IsKeyDown(Enum.KeyCode.A) then direction -= camera.CFrame.RightVector end
        if UIS:IsKeyDown(Enum.KeyCode.Space) then direction += Vector3.new(0, 1, 0) end
        if UIS:IsKeyDown(Enum.KeyCode.LeftControl) then direction -= Vector3.new(0, 1, 0) end

        if direction.Magnitude > 1 then direction = direction.Unit end
        farmFlyVelocity.Velocity = direction * farmFlySpeed
        farmFlyGyro.CFrame = CFrame.lookAt(
            farmRoot.Position,
            farmRoot.Position + camera.CFrame.LookVector
        )
    end

    if farmSwimEnabled and farmSwimVelocity and farmSwimGyro and farmRoot and farmRoot.Parent then
        local camera = workspace.CurrentCamera
        if not camera then return end

        local direction = Vector3.zero
        if UIS:IsKeyDown(Enum.KeyCode.W) then direction += camera.CFrame.LookVector end
        if UIS:IsKeyDown(Enum.KeyCode.S) then direction -= camera.CFrame.LookVector end
        if UIS:IsKeyDown(Enum.KeyCode.D) then direction += camera.CFrame.RightVector end
        if UIS:IsKeyDown(Enum.KeyCode.A) then direction -= camera.CFrame.RightVector end
        if UIS:IsKeyDown(Enum.KeyCode.Space) then direction += Vector3.new(0, 1, 0) end
        if UIS:IsKeyDown(Enum.KeyCode.LeftControl) then direction -= Vector3.new(0, 1, 0) end

        if direction.Magnitude > 1 then direction = direction.Unit end
        local targetVelocity = direction * farmSwimSpeed
        local smoothAlpha = 1 - math.exp(-FARM_SWIM_ACCELERATION * math.max(deltaTime, 0))
        farmSwimCurrentVelocity = farmSwimCurrentVelocity:Lerp(targetVelocity, smoothAlpha)
        farmSwimVelocity.Velocity = farmSwimCurrentVelocity
        farmSwimGyro.CFrame = camera.CFrame
    end
end)

farmRefreshButtons()
farmUpdateBindLabels()

-- 7. ЗАВЕРШЕНИЕ И ОЧИСТКА
-- ==========================================
local stopEventConnection
local shuttingDown = false
local function shutdown(removeGui)
    if shuttingDown then return end
    shuttingDown = true

    stopFarmMovement()
    if farmHeartbeatConnection then
        pcall(function() farmHeartbeatConnection:Disconnect() end)
        farmHeartbeatConnection = nil
    end
    for _, connection in ipairs(farmUiConnections) do
        pcall(function() connection:Disconnect() end)
    end
    table.clear(farmUiConnections)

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