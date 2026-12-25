-- Shared look: status bar, header, rows, tiles and paged lists.

local Blitbuffer = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local ImageWidget = require("ui/widget/imagewidget")
local InputContainer = require("ui/widget/container/inputcontainer")
local LeftContainer = require("ui/widget/container/leftcontainer")
local LineWidget = require("ui/widget/linewidget")
local OverlapGroup = require("ui/widget/overlapgroup")
local RightContainer = require("ui/widget/container/rightcontainer")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local datetime = require("datetime")
local Screen = Device.screen

local ICONS = debug.getinfo(1, "S").source:gsub("^@", ""):match("(.*/)") .. "icons/"

local UI = {}

function UI.px(n) return Screen:scaleBySize(n) end
local px = UI.px

UI.GRAY = Blitbuffer.gray(0.62)
UI.RULE = Blitbuffer.COLOR_LIGHT_GRAY

-- Height so far. Groups remember their layout, so clear it before adding more.
function UI.heightOf(rows)
    local height = rows:getSize().h
    rows:resetLayout()
    return height
end

function UI.margin() return px(22) end

function UI.icon(name, size, on)
    return ImageWidget:new{
        file = ICONS .. name .. (on and "-on" or "") .. ".svg",
        width = px(size), height = px(size), alpha = true, is_icon = true,
    }
end

function UI.text(value, size, opts)
    opts = opts or {}
    return TextWidget:new{
        text = value, face = Font:getFace("cfont", size), bold = opts.bold,
        fgcolor = opts.color, max_width = opts.width,
    }
end

-- Anything that can be tapped.
UI.Tap = InputContainer:extend{ callback = nil, hold_callback = nil }

function UI.Tap:init()
    self.dimen = Geom:new(self[1]:getSize())
    local range = function() return self.dimen end
    self.ges_events = {
        TapIt = { GestureRange:new{ ges = "tap", range = range } },
        HoldIt = { GestureRange:new{ ges = "hold", range = range } },
    }
end

-- Turns black at once, so a tap never feels lost while the next screen loads.
function UI.Tap:blink()
    local area = self.dimen
    if not area.x then return end
    Screen.bb:invertRect(area.x, area.y, area.w, area.h)
    UIManager:setDirty(nil, "fast", area)
    UIManager:forceRePaint()
    UIManager:yieldToEPDC()
    Screen.bb:invertRect(area.x, area.y, area.w, area.h)
    UIManager:setDirty(nil, "ui", area)
end

function UI.Tap:onTapIt()
    if not self.callback then return false end
    self:blink()
    self.callback()
    return true
end

function UI.Tap:onHoldIt()
    if self.hold_callback then self.hold_callback() end
    return self.hold_callback ~= nil
end

function UI.rule(width, color)
    return LineWidget:new{ dimen = Geom:new{ w = width, h = px(1) }, background = color or UI.RULE }
end

-- Left and right content on one line.
function UI.bar(width, height, left, right)
    local size = Geom:new{ w = width, h = height }
    return OverlapGroup:new{
        dimen = size:copy(),
        allow_mirroring = false,
        LeftContainer:new{ dimen = size:copy(), left },
        RightContainer:new{ dimen = size:copy(), right },
    }
end

function UI.row(opts)
    local height = opts.height or px(64)
    local right = HorizontalGroup:new{ align = "center" }
    if opts.right then
        table.insert(right, UI.text(opts.right, 15, { color = Blitbuffer.COLOR_BLACK }))
        table.insert(right, HorizontalSpan:new{ width = px(8) })
    end
    if opts.callback and not opts.plain then table.insert(right, UI.icon("next", 18)) end

    local left = HorizontalGroup:new{ align = "center" }
    local used = right:getSize().w + px(12)
    if opts.icon then
        table.insert(left, UI.icon(opts.icon, opts.icon_size or 28))
        table.insert(left, HorizontalSpan:new{ width = px(16) })
        used = used + px((opts.icon_size or 28) + 16)
    end
    local room = opts.width - used
    local words = VerticalGroup:new{ align = "left",
        UI.text(opts.title, opts.title_size or 20, { bold = opts.bold, width = room }) }
    if opts.subtitle then
        table.insert(words, VerticalSpan:new{ width = px(1) })
        table.insert(words, UI.text(opts.subtitle, 14, { width = room, color = UI.GRAY }))
    end
    table.insert(left, words)
    return UI.Tap:new{
        callback = opts.callback, hold_callback = opts.hold_callback,
        UI.bar(opts.width, height, left, right),
    }
end

-- A square-ish button with an icon over a label. Black when active.
function UI.tile(opts)
    local on = opts.active
    return UI.Tap:new{
        callback = opts.callback, hold_callback = opts.hold_callback,
        FrameContainer:new{
            background = on and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_WHITE,
            color = on and Blitbuffer.COLOR_BLACK or UI.GRAY,
            bordersize = px(1), radius = px(10), padding = 0,
            CenterContainer:new{
                dimen = Geom:new{ w = opts.width - 2 * px(1), h = opts.height },
                VerticalGroup:new{ align = "center",
                    UI.icon(opts.icon, 26, on),
                    VerticalSpan:new{ width = px(5) },
                    UI.text(opts.label, 14, {
                        color = on and Blitbuffer.COLOR_WHITE or Blitbuffer.COLOR_BLACK,
                        width = opts.width - px(10),
                    }),
                },
            },
        },
    }
end

function UI.button(label, width, callback, solid)
    return UI.Tap:new{
        callback = callback,
        FrameContainer:new{
            background = solid and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_WHITE,
            color = Blitbuffer.COLOR_BLACK,
            bordersize = px(1), radius = px(10), padding = 0,
            CenterContainer:new{
                dimen = Geom:new{ w = width - 2 * px(1), h = px(50) },
                UI.text(label, 18, { bold = true,
                    color = solid and Blitbuffer.COLOR_WHITE or Blitbuffer.COLOR_BLACK }),
            },
        },
    }
end

-- Time on the left; radios and battery on the right.
function UI.statusBar(width)
    local NetworkMgr = require("ui/network/manager")
    local power = Device:getPowerDevice()
    local right = HorizontalGroup:new{ align = "center" }
    if NetworkMgr:isWifiOn() then
        table.insert(right, UI.icon("wifi", 15))
        table.insert(right, HorizontalSpan:new{ width = px(8) })
    end
    local charge = power:getCapacity()
    table.insert(right, UI.text(string.format(power:isCharging() and "%d%% +" or "%d%%", charge), 14))
    return UI.bar(width, px(26), UI.text(datetime.secondsToHour(os.time(),
        G_reader_settings:isTrue("twelve_hour_clock")), 14), right)
end

-- Full-screen base -----------------------------------------------------------
-- Subclasses fill `rows` in compose(rows, width).

UI.Screen = InputContainer:extend{
    covers_fullscreen = true,
    title = nil,
    on_back = nil,
}

function UI.Screen:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    self.ges_events = {
        Swipe = { GestureRange:new{ ges = "swipe", range = self.dimen } },
        -- Keep taps from reaching whatever is underneath.
        TapNothing = { GestureRange:new{ ges = "tap", range = self.dimen } },
    }
    self:build()
end

function UI.Screen:onTapNothing() return true end
function UI.Screen:onSwipe() return true end
function UI.Screen:onClose() self:back() return true end

function UI.Screen:back()
    if self.on_back then return self.on_back() end
    UIManager:close(self)
end

function UI.Screen:build()
    local margin = UI.margin()
    local width = self.dimen.w - 2 * margin
    local rows = VerticalGroup:new{ align = "left", VerticalSpan:new{ width = px(6) },
        UI.statusBar(width) }
    if self.title then
        table.insert(rows, VerticalSpan:new{ width = px(6) })
        table.insert(rows, UI.bar(width, px(46),
            UI.Tap:new{
                callback = function() self:back() end,
                HorizontalGroup:new{ align = "center",
                    UI.icon("prev", 24), HorizontalSpan:new{ width = px(8) },
                    UI.text(self.title, 24, { bold = true, width = width - px(60) }) },
            },
            self.headerRight and self:headerRight() or HorizontalSpan:new{ width = 0 }))
        table.insert(rows, VerticalSpan:new{ width = px(4) })
        table.insert(rows, UI.rule(width, Blitbuffer.COLOR_BLACK))
    end
    self:compose(rows, width)
    if self[1] then self[1]:free() end
    self[1] = FrameContainer:new{
        background = Blitbuffer.COLOR_WHITE, bordersize = 0, padding = 0,
        padding_left = margin, padding_right = margin,
        width = self.dimen.w, height = self.dimen.h, rows,
    }
end

-- E-ink keeps the old picture until told otherwise, so every screen asks for a
-- clean redraw when it opens, changes or goes away.
function UI.Screen:onShow() UIManager:setDirty(self, "flashui", self.dimen) end

function UI.Screen:refresh(kind)
    self:build()
    UIManager:setDirty(self, kind or "flashui", self.dimen)
end

function UI.Screen:onCloseWidget()
    UIManager:setDirty(nil, "flashui", self.dimen)
    if self.on_closed then self.on_closed() end
end

-- A paged list of rows -------------------------------------------------------
-- items: { title, subtitle, icon, right, callback, hold_callback }

UI.List = UI.Screen:extend{ items = nil, page = 1, empty = "Nothing here yet." }

local FOOTER = 40

function UI.List:compose(rows, width)
    local row_height = px(64)
    local room = self.dimen.h - UI.heightOf(rows) - px(FOOTER) - px(6)
    self.per_page = math.max(1, math.floor(room / (row_height + px(1))))
    self.pages = math.max(1, math.ceil(#self.items / self.per_page))
    self.page = math.min(self.page, self.pages)
    if #self.items == 0 then
        table.insert(rows, CenterContainer:new{ dimen = Geom:new{ w = width, h = px(200) },
            UI.text(self.empty, 18, { width = width }) })
        return
    end
    local first = (self.page - 1) * self.per_page + 1
    for i = first, math.min(first + self.per_page - 1, #self.items) do
        local item = self.items[i]
        table.insert(rows, UI.row{
            width = width, height = row_height, title = item.title, subtitle = item.subtitle,
            icon = item.icon, right = item.right, plain = item.plain,
            callback = item.callback, hold_callback = item.hold_callback,
        })
        table.insert(rows, UI.rule(width))
    end
    if self.pages > 1 then
        local gap = self.dimen.h - UI.heightOf(rows) - px(FOOTER) - px(4)
        table.insert(rows, VerticalSpan:new{ width = math.max(gap, 0) })
        local function step(icon, by)
            return UI.Tap:new{
                callback = function() self:turn(by) end,
                CenterContainer:new{ dimen = Geom:new{ w = px(80), h = px(FOOTER) }, UI.icon(icon, 20) },
            }
        end
        table.insert(rows, CenterContainer:new{
            dimen = Geom:new{ w = width, h = px(FOOTER) },
            HorizontalGroup:new{ align = "center", step("prev", -1),
                UI.text(string.format("%d of %d", self.page, self.pages), 15), step("next", 1) },
        })
    end
end

function UI.List:turn(by)
    local page = math.max(1, math.min(self.pages, self.page + by))
    if page ~= self.page then
        self.page = page
        -- Turning is gentle. Every sixth turn flashes, to clear old traces.
        self.turns = (self.turns or 0) + 1
        self:refresh(self.turns % 6 == 0 and "flashui" or "ui")
    end
end

function UI.List:onSwipe(_, ges)
    if ges.direction == "west" or ges.direction == "north" then self:turn(1)
    elseif ges.direction == "east" or ges.direction == "south" then self:turn(-1) end
    return true
end

return UI
