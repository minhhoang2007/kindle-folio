local ConfirmBox = require("ui/widget/confirmbox")
local Device = require("device")
local Dispatcher = require("dispatcher")
local Event = require("ui/event")
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local lfs = require("libs/libkoreader-lfs")
local NetworkMgr = require("ui/network/manager")

local Books = require("sh_books")
local HomeScreen = require("sh_home")
local Reading = require("sh_reading")
local Settings = require("sh_settings")
local Share = require("sh_share")
local Transfer = require("sh_transfer")
local Web = require("sh_web")
require("sh_wifi")

local SimpleHome = WidgetContainer:extend{
    name = "simplehome",
    is_doc_only = false,
}

-- Runs once, the first time the plugin loads.
local function firstRun()
    if G_reader_settings:isTrue("simplehome_ready") then return end
    G_reader_settings:saveSetting("language", "en")
    G_reader_settings:saveSetting("start_with", "filemanager")
    G_reader_settings:makeTrue("simplehome_enabled")
    G_reader_settings:makeTrue("simplehome_ready")
end

function SimpleHome:init()
    firstRun()
    Reading.firstRun()
    Dispatcher:registerAction("simplehome_show", {
        category = "none", event = "ShowSimpleHome", title = "Simple Home", general = true,
    })
    self.ui.menu:registerToMainMenu(self)
    if self.ui.document then return end
    if not Share.on then UIManager:scheduleIn(3, Share.startQuietly) end
    if G_reader_settings:isTrue("simplehome_enabled") then
        -- Not when a book is about to open on top of the file browser.
        UIManager:nextTick(function()
            local FileManager = require("apps/filemanager/filemanager")
            if FileManager.instance == self.ui then self:onShowSimpleHome() end
        end)
    end
end

-- While reading: the top left corner goes home, the top right opens the panel.
function SimpleHome:onReaderReady()
    if not Device:isTouchDevice() then return end
    local function corner(name, x, action)
        return {
            id = "simplehome_" .. name,
            ges = "tap",
            screen_zone = { ratio_x = x, ratio_y = 0, ratio_w = 0.14, ratio_h = 0.08 },
            overrides = {
                "tap_top_left_corner", "tap_top_right_corner", "readermenu_tap", "readermenu_ext_tap",
                "tap_forward", "tap_backward", "readerhighlight_tap", "tap_link",
            },
            handler = function()
                action()
                return true
            end,
        }
    end
    self.ui:registerTouchZones({
        corner("home", 0, function() self:onShowSimpleHome() end),
        corner("reading", 0.86, function() Reading.show(self.ui) end),
    })
    if G_reader_settings:nilOrFalse("simplehome_corners_shown") then
        G_reader_settings:makeTrue("simplehome_corners_shown")
        UIManager:scheduleIn(1, function()
            UIManager:show(InfoMessage:new{
                text = "Tap the top left corner to go home.\n\n" ..
                    "Tap the top right corner for reading options.",
            })
        end)
    end
end

function SimpleHome:addToMainMenu(menu_items)
    menu_items.simplehome = {
        text = "Simple Home",
        sorting_hint = "tools",
        sub_item_table = {
            {
                text = "Go to home screen",
                callback = function(touchmenu)
                    if touchmenu then touchmenu:closeMenu() end
                    self:onShowSimpleHome()
                end,
            },
            {
                text = "Show home screen on start",
                checked_func = function() return G_reader_settings:isTrue("simplehome_enabled") end,
                callback = function() G_reader_settings:flipNilOrFalse("simplehome_enabled") end,
            },
        },
    }
end

function SimpleHome:onShowSimpleHome()
    if self.ui.document then
        -- Closing the book brings up the file browser, which shows the home screen.
        G_reader_settings:makeTrue("simplehome_enabled")
        local file = self.ui.document.file
        self.ui:onClose()
        require("apps/filemanager/filemanager"):showFiles(nil, file)
        return true
    end
    self:closeHome()
    if Device.screen:getRotationMode() ~= Device.screen.DEVICE_ROTATED_UPRIGHT then
        self.ui:handleEvent(Event:new("SetRotationMode", Device.screen.DEVICE_ROTATED_UPRIGHT))
    end
    local file = G_reader_settings:readSetting("lastfile")
    if file and (lfs.attributes(file, "mode") ~= "file" or file:find("/help/quickstart", 1, true)) then
        file = nil
    end
    local count = #Books.list()
    local function refresh() if self.home then self.home:refresh() end end
    self.home = HomeScreen:new{
        last = file and { title = Books.title(file), percent = Books.percent(file), cover = Books.cover(file) },
        state = function()
            return { wifi = NetworkMgr:isWifiOn(), sharing = Share.isOn(), books = count }
        end,
        actions = {
            continue = function() self:open(file) end,
            books = function() self:showBooks() end,
            web = function() Web:start(self) end,
            transfer = function() self:showTransfer() end,
            usb = function() self:askUSB() end,
            wifi = function()
                if not NetworkMgr:isWifiOn() then return Settings.pickNetwork(refresh) end
                Share.wifi_by_us = nil
                Share.pause()
                NetworkMgr:disableWifi(nil, true)
                UIManager:scheduleIn(1, refresh)
            end,
            networks = function() Settings.pickNetwork(refresh) end,
            light = Device:hasFrontlight() and function()
                UIManager:broadcastEvent(Event:new("ShowFlDialog"))
            end,
            settings = function() Settings.show(self) end,
        },
        on_closed = function() self.home = nil end,
    }
    UIManager:show(self.home, "full")
    return true
end

function SimpleHome:closeHome()
    if self.home then UIManager:close(self.home) end
    self.home = nil
end

function SimpleHome:open(file)
    self:closeHome()
    require("apps/reader/readerui"):showReader(file)
end

function SimpleHome:showBooks()
    Books.show{
        on_open = function(file) self:open(file) end,
        on_change = function() if self.home then self:onShowSimpleHome() end end,
    }
end

function SimpleHome:showTransfer()
    UIManager:show(Transfer:new{
        on_open = function(file) self:open(file) end,
        on_closed = function() if self.home then self:onShowSimpleHome() end end,
    }, "full")
end

function SimpleHome:askUSB()
    if self.usb_question then UIManager:close(self.usb_question) end
    self.usb_question = ConfirmBox:new{
        text = Settings.launched()
            and "Connect to your computer?\n\nThe Kindle shows up there as a drive. " ..
                "Eject it or unplug the cable to come back here."
            or "Connect to your computer?\n\nKOReader has to close first. Open it again " ..
                "when you are done.",
        ok_text = "Connect to Mac",
        cancel_text = "Just charge",
        ok_callback = function() Settings.connectUSB() end,
    }
    UIManager:show(self.usb_question)
end

function SimpleHome:onCharging()
    -- Every plugin copy hears this, but only one window is in front.
    UIManager:nextTick(function() self:askUSB() end)
end

function SimpleHome:onNotCharging()
    if self.usb_question then UIManager:close(self.usb_question) end
    self.usb_question = nil
end

local function stopSharing()
    UIManager:unschedule(Share.startQuietly)
    Share.stop()
end
function SimpleHome:onSuspend() stopSharing() end
function SimpleHome:onExit() stopSharing() end
function SimpleHome:onResume()
    UIManager:unschedule(Share.startQuietly)
    UIManager:scheduleIn(2, Share.startQuietly)
end
function SimpleHome:onNetworkDisconnected() Share.stop() end

function SimpleHome:onCloseWidget() self:closeHome() end

return SimpleHome
