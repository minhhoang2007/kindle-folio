local Blitbuffer = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local ImageWidget = require("ui/widget/imagewidget")
local ProgressWidget = require("ui/widget/progresswidget")
local TextBoxWidget = require("ui/widget/textboxwidget")
local UI = require("sh_ui")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Font = require("ui/font")
local px = UI.px

-- Actions and state come from main.lua.
local HomeScreen = UI.Screen:extend{
    last = nil,       -- { title, percent, cover } of the current book
    actions = nil,
    state = nil,      -- function returning { wifi, sharing, books }
}

function HomeScreen:init()
    UI.Screen.init(self)
    self.tick = function()
        self:refresh("ui")
        UIManager:scheduleIn(60, self.tick)
    end
    UIManager:scheduleIn(60, self.tick)
end

function HomeScreen:back() end

function HomeScreen:currentBook(width)
    local last, cover_w, cover_h = self.last, px(96), px(134)
    local cover
    if last.cover then
        cover = FrameContainer:new{ bordersize = px(1), color = UI.GRAY, padding = 0,
            ImageWidget:new{ file = last.cover, width = cover_w - px(2), height = cover_h - px(2) } }
    else
        cover = UI.icon("book", 48)
    end
    local room = width - cover_w - px(20) - 2 * px(14)
    local percent = last.percent or 0
    return UI.Tap:new{
        callback = self.actions.continue,
        FrameContainer:new{
            background = Blitbuffer.COLOR_WHITE, color = UI.GRAY,
            bordersize = px(1), radius = px(12), padding = px(13),
            HorizontalGroup:new{ align = "center",
                CenterContainer:new{ dimen = Geom:new{ w = cover_w, h = cover_h }, cover },
                HorizontalSpan:new{ width = px(20) },
                VerticalGroup:new{ align = "left",
                    UI.text("CONTINUE READING", 12, { color = UI.GRAY, bold = true }),
                    VerticalSpan:new{ width = px(4) },
                    TextBoxWidget:new{ text = last.title, face = Font:getFace("cfont", 21), bold = true,
                        width = room, height = px(60), height_adjust = true, height_overflow_show_ellipsis = true },
                    VerticalSpan:new{ width = px(12) },
                    ProgressWidget:new{ width = room, height = px(8), percentage = percent,
                        margin_h = 0, margin_v = 0, bordersize = 0, radius = 0,
                        bgcolor = Blitbuffer.COLOR_LIGHT_GRAY, fillcolor = Blitbuffer.COLOR_BLACK },
                    VerticalSpan:new{ width = px(5) },
                    UI.text(string.format("%d%% read", math.floor(percent * 100 + 0.5)), 14),
                },
            },
        },
    }
end

function HomeScreen:compose(rows, width)
    local state = self.state()
    local function space(n) table.insert(rows, VerticalSpan:new{ width = px(n) }) end
    space(10)
    if self.last then
        table.insert(rows, self:currentBook(width))
        space(10)
    end
    local items = {
        { "library", "Library", state.books == 1 and "1 book" or state.books .. " books", self.actions.books },
        { "globe", "Web", "Wikipedia, free books and papers", self.actions.web },
        { "transfer", "Transfer", state.sharing and "Ready for your Mac" or "Swap books with your Mac",
            self.actions.transfer },
    }
    for i, item in ipairs(items) do
        table.insert(rows, UI.row{ width = width, height = px(78), icon = item[1], icon_size = 32,
            title = item[2], title_size = 22, bold = true, subtitle = item[3], callback = item[4] })
        if i < #items then table.insert(rows, UI.rule(width)) end
    end

    local tiles = {
        { icon = "wifi", label = "Wi-Fi", active = state.wifi, callback = self.actions.wifi,
            hold_callback = self.actions.networks },
        { icon = "computer", label = "USB", callback = self.actions.usb },
        { icon = "settings", label = "Settings", callback = self.actions.settings },
    }
    if self.actions.light then
        table.insert(tiles, 3, { icon = "light", label = "Light", callback = self.actions.light })
    end
    local gap, height = px(10), px(78)
    local each = math.floor((width - gap * (#tiles - 1)) / #tiles)
    local group = HorizontalGroup:new{ align = "center" }
    for i, tile in ipairs(tiles) do
        tile.width, tile.height = each, height
        table.insert(group, UI.tile(tile))
        if i < #tiles then table.insert(group, HorizontalSpan:new{ width = gap }) end
    end
    local left = self.dimen.h - UI.heightOf(rows) - group:getSize().h - px(20)
    table.insert(rows, VerticalSpan:new{ width = math.max(left, px(8)) })
    table.insert(rows, group)
end

function HomeScreen:onCloseWidget()
    UIManager:unschedule(self.tick)
    UI.Screen.onCloseWidget(self)
end

return HomeScreen
