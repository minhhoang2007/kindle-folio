local ConfirmBox = require("ui/widget/confirmbox")
local Event = require("ui/event")
local InfoMessage = require("ui/widget/infomessage")
local NetworkMgr = require("ui/network/manager")
local Share = require("sh_share")
local UI = require("sh_ui")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")

local JOB = "/etc/upstart/simplehome.conf"
local NEXT = "/tmp/simplehome-next"

local Settings = {}

local function say(text) UIManager:show(InfoMessage:new{ text = text }) end

function Settings.startsAtPowerOn() return lfs.attributes(JOB, "mode") == "file" end

-- True when our own launcher started KOReader, so it can bring it back.
function Settings.launched()
    local f = io.open("/tmp/simplehome-run.pid")
    local pid = f and f:read("*n")
    if f then f:close() end
    return pid ~= nil and lfs.attributes("/proc/" .. pid, "mode") == "directory"
end

function Settings.leave(next_step)
    local note = InfoMessage:new{ text = next_step and "Getting the drive ready…" or "Closing…" }
    UIManager:show(note)
    UIManager:forceRePaint()
    Share.stop()
    if next_step then
        local f = io.open(NEXT, "w")
        if f then f:write(next_step) f:close() end
    end
    -- This saves everything and closes the book or file browser. Other windows,
    -- like the list this was tapped on, would keep KOReader open, so end it too.
    UIManager:broadcastEvent(Event:new("Exit"))
    UIManager:scheduleIn(0.2, function() UIManager:quit(0) end)
end

function Settings.connectUSB() Settings.leave("usb") end

function Settings.pickNetwork(done) require("sh_wifi").show(done) end

local function setPowerOn(path, on, list)
    if lfs.attributes("/etc/upstart", "mode") ~= "directory" then
        return say("This only works on a Kindle.")
    end
    os.execute(string.format("sh '%s/boot/autostart.sh' %s >/tmp/simplehome-autostart.log 2>&1",
        path, on and "on" or "off"))
    if Settings.startsAtPowerOn() == on then
        say(on and "Done. Simple Home will open when the Kindle starts."
            or "Done. The Kindle will start normally.")
    else
        say("That did not work. Nothing was changed.")
    end
    list:reload()
end

function Settings.show(plugin)
    local list
    local function items()
        local network = NetworkMgr:isWifiOn() and NetworkMgr:getCurrentNetwork()
        local auto = Settings.startsAtPowerOn()
        local rows = {
            { icon = "wifi", title = "Wi-Fi network", subtitle = "Choose a network",
                right = network and network.ssid or (NetworkMgr:isWifiOn() and "Not connected" or "Off"),
                callback = function() Settings.pickNetwork(function() list:reload() end) end },
            { icon = "transfer", title = "Always ready for books",
                subtitle = "Keeps Wi-Fi on while the Kindle is awake. Uses more battery.",
                right = Share.always() and "On" or "Off", plain = true,
                callback = function()
                    local on = not Share.always()
                    G_reader_settings:saveSetting("simplehome_always", on)
                    Share.paused = nil
                    if on then Share.startQuietly() else Share.stop() end
                    list:reload()
                end },
            { icon = "power", title = "Open when the Kindle starts",
                subtitle = "Go straight to Simple Home after a restart",
                right = auto and "On" or "Off", plain = true,
                callback = function()
                    UIManager:show(ConfirmBox:new{
                        text = auto and "Start the Kindle normally again?" or
                            "Open Simple Home every time the Kindle starts?\n\n" ..
                            "This adds one small file to the system. To skip it once, " ..
                            "restart the Kindle with the cable plugged into a computer.",
                        ok_text = auto and "Turn off" or "Turn on",
                        ok_callback = function() setPowerOn(plugin.path, not auto, list) end,
                    })
                end },
            { icon = "computer", title = "Connect by USB cable", subtitle = "Show the Kindle as a drive on your computer",
                callback = function() plugin:askUSB() end },
            { icon = "menu", title = "Full KOReader menu", subtitle = "Every option, for when you need it",
                callback = function()
                    UIManager:close(list)
                    plugin:closeHome()
                    plugin.ui.menu:onShowMenu()
                end },
            { icon = "exit", title = "Exit to Kindle", subtitle = "Back to Amazon's home screen",
                callback = function()
                    UIManager:show(ConfirmBox:new{
                        text = "Leave Simple Home?", ok_text = "Exit",
                        ok_callback = function() Settings.leave() end,
                    })
                end },
        }
        return rows
    end
    list = UI.List:new{ title = "Settings", items = items() }
    function list:reload()
        self.items = items()
        self:refresh()
    end
    UIManager:show(list)
end

return Settings
