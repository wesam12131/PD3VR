local PD3UI     = {}
local uevrUtils = require("libs/uevr_utils")
local plugin    = require("libs/core/plugin")

function PD3UI.Init()
end

local widgetClasses = {
    ["TextBlock"]   = "Class /Script/UMG.TextBlock",
    ["Text"]        = "Class /Script/UMG.TextBlock",
    ["ProgressBar"] = "Class /Script/UMG.ProgressBar",
    ["Image"]       = "Class /Script/UMG.Image",
    ["Border"]      = "Class /Script/UMG.Border",
    ["Button"]      = "Class /Script/UMG.Button",
}
PD3UI.colorPallete = {
    ["White"]       = uevrUtils.color_from_rgba(1, 1, 1, 1),
    ["Black"]       = uevrUtils.color_from_rgba(0, 0, 0, 1),
    ["Transparent"] = uevrUtils.color_from_rgba(0, 0, 0, 0),
    ["Background"]  = uevrUtils.color_from_rgba(0.0014, 0.0014, 0.0039, 0.75), -- dark see-through panel
    ["Gray"]        = uevrUtils.color_from_rgba(0.325, 0.325, 0.325, 1),
    ["Red"]         = uevrUtils.color_from_rgba(0.793, 0.029, 0.029, 1),
    ["Green"]       = uevrUtils.color_from_rgba(0.071, 0.699, 0.133, 1),
    ["Blue"]        = uevrUtils.color_from_rgba(0.047, 0.325, 1, 1),
    ["Yellow"]      = uevrUtils.color_from_rgba(1, 0.612, 0.029, 1),
}
local ColorSetFunctions = {
    ["Text"]        = "SetColorAndOpacity",
    ["TextBlock"]   = "SetColorAndOpacity",
    ["Image"]       = "SetColorAndOpacity",
    ["ProgressBar"] = "SetFillColorAndOpacity",
    ["Border"]      = "SetBrushColor",
    ["Button"]      = "SetBackgroundColor"
}

local function SetWidgetColor(widget, widgetType, color)
    -- TextBlock wants a SlateColor, which is a wrapper around the colour
    local value = color
    if widgetType == "Text" or widgetType == "TextBlock" then
        -- TextBlock wants a SlateColor wrapper around the colour
        value = uevrUtils.get_struct_object("ScriptStruct /Script/SlateCore.SlateColor")
        value.SpecifiedColor = color
        value.ColorUseRule = 0
    end
    widget[ColorSetFunctions[widgetType]](widget, value)
end

local function SetUIText(obj, text, fn)
    -- Ftext returns nil in lua so c++ handles the dirty work once more
    uevr.api:dispatch_custom_event("CallWithText",string.format("%X|%s|%s", obj:get_address(), fn or "SetText", text))
end

    function PD3UI.CreateWidget(WidgetType, alignment, WidgetColor, BackgroundColor)
    local UserWidget = uevrUtils.createWidget("Class /Script/UMG.UserWidget")
    local Widget = uevrUtils.spawn_object(widgetClasses[WidgetType], UserWidget.WidgetTree)
    local border

    local obj = { Content = Widget, Root = UserWidget, Type = WidgetType }

    function obj:SetColor(color)
        SetWidgetColor(self.Content, self.Type, color)
    end

    function obj:SetText(text)
        SetUIText(self.Content, text)
    end
    function obj:DestroyWidget()
           if uevrUtils.getValid(self.Root) then
        self.Root:RemoveFromParent()   -- takes it off the screen
    end

end

    if WidgetColor then SetWidgetColor(Widget, WidgetType, WidgetColor) end

    if alignment or BackgroundColor then
        border = uevrUtils.spawn_object("Class /Script/UMG.Border", obj.Root.WidgetTree)
        SetWidgetColor(border, "Border", BackgroundColor or PD3UI.colorPallete["Transparent"])

        if alignment then
            border:SetHorizontalAlignment(alignment) -- center
            border:SetVerticalAlignment(alignment) -- center
        end

        border:SetContent(Widget)
    end

    obj.Root.WidgetTree.RootWidget = border or Widget
     obj.Root:AddToViewport(0)

    return obj
end


return PD3UI
