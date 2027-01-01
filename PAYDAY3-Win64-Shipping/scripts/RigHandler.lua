
    print("------------------")

-- 2D TO 3D markers

--  port interactions (50%)
-- Fix left handed mode by mirroring rotation of dynIK_lefthand
--


-- Idea for future interactions:
-- Toggle for burst/auto/semi?
-- Fix shotgun placements by including a {BoltBones = {Bone = {restx/Pos}},}
--
-- Bolt grip placement needs to be back on pistols for chamber to be viewed


-- Dynamic "Tool" holster slot, in which it only appears when your directly looking or very very-near (InHover distance?) of an interaction
-- This is really good, helps get rid of annoying stuff like having to get a slot for everything, med-syringe ( ithink that exists?), drill, ect ect    


-- Bolt grip placement needs to be back on pistols for chamber to be viewed


    local uevrUtils = require("libs/uevr_utils")
    local controllers = require('libs/controllers')
    local attachments = require("libs/attachments")
    local interaction = require("libs/interaction")
    local uevrLib = require("libs/core/uevr_lib")
    local animation = require('libs/animation')
    local hands = require('libs/hands')
    local input = require("libs/input")
    local remap = require("libs/remap")
    local pawnModule = require("libs/pawn")
  --  
    local NativeModule = require("PD3GameplayModes/Native")
    local ExperimentalModule = require("PD3GameplayModes/Experimental")
    local PD3UserSettings = require("libs/config/PD3UserConfig")




    local isrestricted = false
    local isDeveloperMode = true
    local setLogLevel = LogLevel.Off
    local function InitVR(pawn)
        print("RigHandler.lua loaded")
      
        -------------------------------------
        uevrUtils.setDeveloperMode(true)

        --- Set debug
        uevrUtils.setLogLevel(setLogLevel)
        interaction.setLogLevel(setLogLevel)
        pawnModule.setLogLevel(setLogLevel)
        attachments.setLogLevel(setLogLevel)
        hands.setLogLevel(setLogLevel)
        input.setLogLevel(setLogLevel)
        ---- Init modules


local currentMode = PD3UserSettings.Settings["HandCoupling"]


        pawn.CharacterMovement.bOrientRotationToMovement = false
        pawn.bUseControllerRotationYaw = false




      

                if currentMode == "Native" then
                    NativeModule.ActivateNativeMode(pawn)
                elseif currentMode == "Experimental" then
                    hands.setAutoHandleInput(true)
            ExperimentalModule.ActivateExperimentalMode(pawn)
                end
                return false    
    end
    local function InitiateDefferedInit()
    loopUntil("WaitforEssentials",50,function()
        local pawn = uevrUtils.get_local_pawn()
        local playerController = uevrUtils.get_player_controller()
        
        if not (uevrUtils.validate_object(playerController) and playerController.StateName) then return true end
            if not (pawn and uevrUtils.validate_object(pawn) and pawn.CurrentEquippable) then  return true end
             if not (uevrUtils.validate_object(pawn.Mesh1P)) then return end
            if  not (pawn.CurrentEquippable.Mesh and uevrUtils.validate_object(pawn.CurrentEquippable.Mesh)) then return true end

        if  playerController.StateName:to_string() == "Playing" and playerController.AcknowledgedPawn.Mesh1P then
            if not PD3UserSettings.IsInitiated then PD3UserSettings.Init() end

            InitVR(pawn)
            return false
        else
        end
    end)
    end




-- Phone doesnt unequip properly and stays stuck
-- Custom visulaization for grenade?
-- phone activation doesn't work

    uevrUtils.initUEVR(uevr,function() 
          local IKConfig = require("libs/config/ik_config_dev")
            interaction.init(isDeveloperMode)
        attachments.init(isDeveloperMode)
        --input.setAimRotationOffset(uevrUtils.rotator(0, PD3UserSettings.Settings["PreferredHand"] == 0 and 11.5 or -11.5, 0))
        pawnModule.init(isDeveloperMode)
        input.init(isDeveloperMode)
        remap.init(isDeveloperMode)

input.setAimCameraOverride(true)  -- always aim like aimCamera = "None"
input.setAimCameraOverride("Pawn.FPCameraAttachment")
--input.setOverridePawnRotationMode(input.PawnRotationMode.LOCKED)  -- what New Profile uses, stops the spin
    input.setPlayerControllerRotationFollowsBody(true)
    input.setBodyYawWritesSuppressed(false)
    input.setRotationModeRotationDisabled(false)

    hands.setAutoHandleInput(true)
    hands.setAutoCreateHands(false)
    --hands.enableConfigurationTool()


        InitiateDefferedInit()
        end)




    -- for now just keep checking maskState until you find a good hook to hook on event
    -- C++ cleanup, important otherwise a crash might happen
    -- firedcount is here cause this function is called when the script is restarted, so skip it and look for real level change callbacks
    -- the reason I use numbers to track if it fired is because
    -- the events fire when the script resets, so I add one when the script resets and if it fires again without being reset I know it is a real level change
    local FiredCountPreLevel = 0
    local FiredCountLevel = 0
    local function cleanup()
            uevr.api:dispatch_custom_event("Restrict",serializeTable({ "GA_Reload", "GA_PlayerEndCycleReload", "GA_Melee" }, false))    -- restore real handle
            uevr.api:dispatch_custom_event("Cleanup") -- C++ cleanup

            ClearCallbacks()
            RestrictAbilities(false)

        uevrUtils.destroyDeferral("Bolting")

    end
    uevr.sdk.callbacks.on_script_reset(cleanup)

    uevrUtils.registerLevelChangeCallback(function(levelName)
        FiredCountLevel = FiredCountLevel + 1
        if FiredCountLevel > 1 then
        InitiateDefferedInit()
  
        end
    end)
    uevrUtils.registerPreLevelChangeCallback(function()
        cleanup()
        InitiateDefferedInit()
    end)
