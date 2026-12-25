-- Choosing a Wi-Fi network, on a full page of its own.

local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local NetworkMgr = require("ui/network/manager")
local Share = require("sh_share")
local UI = require("sh_ui")
local UIManager = require("ui/uimanager")

local Wifi = {}

local function say(text) UIManager:show(InfoMessage:new{ text = text }) end

local function busy(text)
    local note = InfoMessage:new{ text = text, dismissable = false }
    UIManager:show(note)
    UIManager:forceRePaint()
    return note
end

local function signal(network)
    local quality = network.signal_quality or 0
    return quality > 75 and "Strong" or quality > 50 and "Good" or quality > 25 and "Fair" or "Weak"
end

function Wifi.show(done)
    local list, networks, connect

    local function row(network)
        local locked = (network.flags or ""):find("WPA") ~= nil
        return { icon = "wifi", title = network.ssid, plain = true, right = signal(network),
            subtitle = network.connected and "Connected" or network.password and "Saved"
                or locked and "Needs a password" or "Open",
            callback = function() connect(network, locked) end }
    end

    local function rows()
        local on = NetworkMgr:isWifiOn()
        local items = {{ icon = "power", title = "Wi-Fi", right = on and "On" or "Off", plain = true,
            subtitle = on and "Tap to turn off" or "Tap to turn on",
            callback = function()
                if on then
                    Share.wifi_by_us = nil
                    Share.pause()
                    NetworkMgr:disableWifi(nil, true)
                    networks = nil
                    UIManager:scheduleIn(1, function() list:reload() end)
                else
                    list:scan()
                end
            end }}
        for _, network in ipairs(networks or {}) do table.insert(items, row(network)) end
        return items
    end

    list = UI.List:new{ title = "Wi-Fi", items = rows(),
        headerRight = function(self)
            return UI.Tap:new{ callback = function() self:scan() end, UI.text("Scan again", 15) }
        end,
        on_closed = function()
            list.closed = true
            if done then done() end
        end,
    }

    function list:reload()
        if self.closed then return end
        self.items = rows()
        self:refresh()
    end

    function list:scan()
        if self.closed then return end
        local note = busy("Looking for networks…")
        if not NetworkMgr:isWifiOn() then
            Share.wifi_by_us = nil
            if require("device"):isKindle() then NetworkMgr:restoreWifiAsync() else NetworkMgr:turnOnWifi() end
        end
        -- Give the radio a moment, and the message a chance to show.
        UIManager:scheduleIn(1.5, function()
            local found = NetworkMgr:getNetworkList() or {}
            if #found == 0 then found = NetworkMgr:getNetworkList() or {} end
            UIManager:close(note)
            networks = {}
            for _, network in ipairs(found) do
                if network.ssid then table.insert(networks, network) end
            end
            table.sort(networks, function(a, b)
                if (a.connected or false) ~= (b.connected or false) then return a.connected or false end
                return (a.signal_quality or 0) > (b.signal_quality or 0)
            end)
            self:reload()
        end)
    end

    local function join(network)
        local note = busy("Connecting to " .. network.ssid .. "…")
        Share.stop()
        NetworkMgr:authenticateNetwork(network)
        local tries = 0
        local function check()
            tries = tries + 1
            local current = NetworkMgr:getCurrentNetwork()
            local ready = current and current.ssid == network.ssid and NetworkMgr:isConnected()
            if not ready and tries < 25 then return UIManager:scheduleIn(1, check) end
            UIManager:close(note)
            for _, other in ipairs(networks or {}) do other.connected = ready and other == network or nil end
            if ready then
                Share.paused = nil
                UIManager:scheduleIn(1, Share.startQuietly)
            else
                say("Could not connect to " .. network.ssid .. ". Check the password.")
            end
            list:reload()
        end
        UIManager:scheduleIn(1, check)
    end

    function connect(network, locked)
        if network.connected then return end
        if network.password or not locked then
            if not network.password then NetworkMgr:saveNetwork(network) end
            return join(network)
        end
        local dialog
        dialog = InputDialog:new{
            title = network.ssid,
            input_hint = "Password",
            text_type = "password",
            buttons = {{
                { text = "Cancel", id = "close", callback = function() UIManager:close(dialog) end },
                { text = "Connect", is_enter_default = true, callback = function()
                    local password = dialog:getInputText()
                    if #password < 8 then return say("Wi-Fi passwords have at least 8 characters.") end
                    UIManager:close(dialog)
                    network.password = password
                    NetworkMgr:saveNetwork(network)
                    join(network)
                end },
            }},
        }
        UIManager:show(dialog)
        dialog:onShowKeyboard()
    end

    UIManager:show(list)
    if NetworkMgr:isWifiOn() then UIManager:nextTick(function() list:scan() end) end
end

return Wifi
