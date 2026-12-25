local Books = require("sh_books")
local Blitbuffer = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local ConfirmBox = require("ui/widget/confirmbox")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local ProgressWidget = require("ui/widget/progresswidget")
local Share = require("sh_share")
local TextBoxWidget = require("ui/widget/textboxwidget")
local UI = require("sh_ui")
local UIManager = require("ui/uimanager")
local VerticalSpan = require("ui/widget/verticalspan")
local px = UI.px

local Transfer = UI.Screen:extend{ title = "Transfer", on_open = nil }

local function key(now) return now.headline .. now.detail .. math.floor((now.done or 0) * 20) end

function Transfer:init()
    Share.start()
    Share.listener = function()
        local now = self:describe()
        if key(now) ~= self.shown then
            self:refresh(now.headline == self.headline and "ui" or "flashui")
        end
    end
    UI.Screen.init(self)
end

function Transfer:describe()
    local state = Share.state
    if not Share.on then
        return { headline = "Transfer is off", detail = Share.problem or "", off = true }
    elseif state == "wifi" then
        return { headline = "Connecting to Wi-Fi…", detail = "It turns off again when you are done." }
    elseif state == "receiving" or state == "sending" then
        return { headline = state == "receiving" and "Receiving" or "Sending", detail = Share.file or "",
            done = (Share.done or 0) / math.max(Share.size or 1, 1) }
    elseif Share.last then
        local speed = Share.speed and string.format("\n%.1f MB/s", Share.speed / 1e6) or ""
        return { headline = "Received", book = Share.last, detail = Books.title(Share.last) .. speed }
    elseif state == "connected" then
        return { headline = "Mac connected", detail = "Drop a book on Kindle Drop." }
    end
    return { headline = "Ready", detail = Share.isPaired()
        and "On your Mac, right-click a book and choose Send to Kindle."
        or "Open Kindle Drop on your Mac and click Refresh." }
end

function Transfer:compose(rows, width)
    local now = self:describe()
    self.shown, self.headline = key(now), now.headline
    local function center(widget)
        table.insert(rows, CenterContainer:new{
            dimen = Geom:new{ w = width, h = widget:getSize().h }, widget })
    end
    local function space(n) table.insert(rows, VerticalSpan:new{ width = px(n) }) end
    local function note(text, size, share, color)
        center(TextBoxWidget:new{ text = text, face = Font:getFace("cfont", size),
            width = math.floor(width * share), alignment = "center", fgcolor = color })
    end

    space(64)
    center(UI.icon(now.book and "check" or "transfer", 72))
    space(24)
    center(UI.text(now.headline, 28, { bold = true, width = width }))
    space(10)
    note(now.detail ~= "" and now.detail or " ", 18, 0.9)
    space(26)
    if now.done then
        center(ProgressWidget:new{ width = math.floor(width * 0.8), height = px(12),
            percentage = math.min(now.done, 1), fillcolor = Blitbuffer.COLOR_BLACK })
        space(8)
        center(UI.text(string.format("%d%%", now.done * 100), 16))
        space(20)
    end
    if now.book then
        table.insert(rows, UI.button("Read now", width, function()
            UIManager:close(self)
            self.on_open(now.book)
        end, true))
        space(14)
    end
    if now.off then
        table.insert(rows, UI.button("Turn on", width, function() Share.start() end, true))
    else
        table.insert(rows, UI.button("Turn off", width, function() Share.pause() end))
    end
    if Share.isPaired() and not now.done then
        space(14)
        table.insert(rows, UI.button("Forget paired Macs", width, function() self:forget() end))
    end
    space(24)
    if Share.on and Share.address then
        note((Share.network and Share.network .. "   " or "") .. Share.address, 14, 0.9, UI.GRAY)
        space(6)
    end
    note(Share.always()
        and "You do not need to stay here. Books arrive whenever the Kindle is awake and on the same Wi-Fi as your Mac."
        or "The Mac has to be on the same Wi-Fi or phone hotspot. You can go back and keep reading.",
        14, 0.8, UI.GRAY)
end

function Transfer:forget()
    UIManager:show(ConfirmBox:new{
        text = "Forget every Mac that was allowed before?",
        ok_text = "Forget",
        ok_callback = function()
            Share.forget()
            self:refresh()
        end,
    })
end

function Transfer:onCloseWidget()
    Share.listener = nil
    UI.Screen.onCloseWidget(self)
end

return Transfer
