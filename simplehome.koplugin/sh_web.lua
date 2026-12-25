-- A small text browser: a start page of sites, a page viewer, and downloads.

local ButtonDialog = require("ui/widget/buttondialog")
local ConfirmBox = require("ui/widget/confirmbox")
local Geom = require("ui/geometry")
local CenterContainer = require("ui/widget/container/centercontainer")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local NetworkMgr = require("ui/network/manager")
local ScrollHtmlWidget = require("ui/widget/scrollhtmlwidget")
local Trapper = require("ui/trapper")
local UIManager = require("ui/uimanager")
local VerticalSpan = require("ui/widget/verticalspan")
local url = require("socket.url")
local util = require("util")
local Books = require("sh_books")
local Page = require("sh_page")
local UI = require("sh_ui")
local px = UI.px

local CSS = [[
@page { margin: 0; font-family: 'Noto Sans'; }
body { margin: 0; line-height: 1.35; }
a, a:link { color: black; text-decoration: underline; }
p { margin: 0.5em 0; }
h1 { font-size: 1.35em; } h2 { font-size: 1.2em; } h3 { font-size: 1.1em; margin: 0.8em 0 0.1em; }
pre, code { font-family: 'Droid Sans Mono'; font-size: 0.8em; }
ul, ol { margin: 0.4em 0; padding-left: 1.2em; } li { margin: 0.45em 0; }
]]

local SITES = {
    { "Wikipedia", "https://en.wikipedia.org/w/index.php?search=%s", nil, "Any topic, or vi: and a topic in Vietnamese",
        icon = "globe", about = "Look something up" },
    { "Project Gutenberg", "https://www.gutenberg.org/ebooks/search/?query=%s",
        "https://www.gutenberg.org/ebooks/search/?sort_order=downloads", "Title or author",
        icon = "book", about = "Classic books, free to download" },
    { "Standard Ebooks", "https://standardebooks.org/ebooks?query=%s",
        "https://standardebooks.org/ebooks", "Title or author",
        icon = "library", about = "Carefully made free ebooks" },
    { "arXiv", "https://arxiv.org/search/?searchtype=all&query=%s&size=25&order=", nil, "Title, author or topic",
        icon = "paper", about = "Research papers" },
    { "GitHub", "https://github.com/search?type=repositories&q=%s", nil, "Search repositories, or type owner/repo",
        icon = "code", about = "Repositories, files and releases" },
}
local WEB_SEARCH = "https://html.duckduckgo.com/html/?q=%s"

local KEPT = 8

local Web = {}

local function say(message)
    UIManager:show(InfoMessage:new{ text = message })
end

local function bookmarks()
    return G_reader_settings:readSetting("simplehome_bookmarks") or {}
end

-- Page viewer ---------------------------------------------------------------

local Viewer = UI.Screen:extend{ page = nil, web = nil, place = 1 }

-- A finger is wider than a line of text, so a near miss counts as a hit.
local function nearestLink(box, pos)
    local page = box.document:openPage(box.page_number)
    local links = page:getPageLinks()
    page:close()
    local best, best_distance = nil, px(12)
    for _, link in ipairs(links) do
        local dx = math.max(link.x0 - pos.x, 0, pos.x - link.x1)
        local dy = math.max(link.y0 - pos.y, 0, pos.y - link.y1)
        local distance = math.max(dx, dy)
        if link.uri and distance < best_distance then best, best_distance = link, distance end
    end
    return best
end

function Viewer:headerRight()
    local group = HorizontalGroup:new{ align = "center" }
    for _, item in ipairs({
        { "bookmark", function() self.web:bookmark() end },
        { "search", function() self.web:ask(self.web.site) end },
        { "close", function() self.web:close() end },
    }) do
        table.insert(group, UI.Tap:new{ callback = item[2], CenterContainer:new{
            dimen = Geom:new{ w = px(46), h = px(46) }, UI.icon(item[1], 22) } })
    end
    return group
end

function Viewer:back() self.web:back() end

function Viewer:compose(rows, width)
    table.insert(rows, VerticalSpan:new{ width = px(4) })
    self.scroller = ScrollHtmlWidget:new{
        html_body = self.page.html,
        css = CSS,
        default_font_size = px(19),
        width = width,
        height = self.dimen.h - UI.heightOf(rows) - px(8),
        dialog = self,
        html_link_tapped_callback = function(link)
            if link.uri then self.web:open(link.uri) end
        end,
    }
    local box = self.scroller.htmlbox_widget
    box.getLinkByPosition = nearestLink
    if self.place > 1 and self.place <= box.page_count then
        box:setPageNumber(self.place)
        self.scroller:_updateScrollBar()
    end
    table.insert(rows, self.scroller)
end

function Viewer:onSwipe(_, ges)
    if ges.direction == "west" then self.scroller:scrollText(1)
    elseif ges.direction == "east" then self.scroller:scrollText(-1) end
    return true
end

-- Browsing ------------------------------------------------------------------

function Web:start(plugin)
    self.plugin = plugin
    self.history = {}
    self:showSites()
end

function Web:showSites()
    local items = {{ icon = "search", title = "Search the web", subtitle = "Or type an address",
        callback = function() self:ask() end }}
    for i, mark in ipairs(bookmarks()) do
        table.insert(items, { icon = "bookmark", title = mark.title,
            subtitle = mark.address:gsub("^https?://", ""),
            callback = function()
                self.site = nil
                self:open(mark.address)
            end,
            hold_callback = function() self:unbookmark(i) end })
    end
    for _, site in ipairs(SITES) do
        table.insert(items, { icon = site.icon, title = site[1], subtitle = site.about,
            callback = function() self:ask(site) end })
    end
    local old = self.sites
    self.sites = UI.List:new{ title = "Web", items = items, on_back = function() self:close() end }
    if old then UIManager:close(old) end
    UIManager:show(self.sites)
end

-- Searching again from a page stays on the same site.
function Web:ask(site)
    self.site = site
    local dialog
    local function go()
        local input = util.trim(dialog:getInputText())
        local address, typed
        if input == "" then
            address = site and site[3]
            if not address then return end
        elseif input:match("^https?://%S+$") then
            address = input
        elseif site then
            if site[1] == "GitHub" and input:match("^[%w%-]+/[%w%-%._]+$") then
                address = "https://github.com/" .. input
            elseif site[1] == "Wikipedia" and input:match("^%l%l%l?:%s*%S") then
                local lang, topic = input:match("^(%l+):%s*(.+)$")
                address = site[2]:gsub("//en%.", "//" .. lang .. "."):format(url.escape(topic))
            else
                address = site[2]:format(url.escape(input))
            end
        elseif not input:find("%s") and (input .. "/"):match("^%w[%w%-%.]*%.%a%a+:?%d*[/?]") then
            address = "https://" .. input
            typed = input
        else
            address = WEB_SEARCH:format(url.escape(input))
        end
        UIManager:close(dialog)
        self:open(address, typed)
    end
    dialog = InputDialog:new{
        title = site and site[1] or "Search or type an address",
        input_hint = site and site[4] or "example.com, or words to search for",
        buttons = {{
            { text = "Cancel", id = "close", callback = function() UIManager:close(dialog) end },
            { text = (site and site[3]) and "Search or browse" or "Go", is_enter_default = true, callback = go },
        }},
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function Web:online(action)
    if NetworkMgr:isConnected() then return action() end
    self.wifi_by_us = true
    NetworkMgr:turnOnWifiAndWaitForConnection(action)
end

-- `typed` is what was typed when the address is only a guess at it.
function Web:open(address, typed)
    if not address:match("^https?://") then return say("The Kindle cannot open that link.") end
    self:online(function()
        Trapper:wrap(function()
            local note = InfoMessage:new{ text = "Loading…  (tap to cancel)" }
            UIManager:show(note)
            UIManager:forceRePaint()
            local done, page = Trapper:dismissableRunInSubprocess(function()
                local function try(target)
                    local ok, result = pcall(Page.load, target)
                    return ok and result or { error = "Could not read that page" }
                end
                local result = try(address)
                if typed and result.unreachable then
                    result = try("http://" .. typed)
                    if result.unreachable then result = try(WEB_SEARCH:format(url.escape(typed))) end
                end
                return result
            end, note)
            UIManager:close(note)
            if not done then return end
            page = page or { error = "Could not read that page" }
            if page.error then return self:failed(page, address, typed) end
            if page.book then return self:offer(page) end
            self:remember()
            self.current = { address = page.address, title = page.title and page.title ~= "" and page.title or page.address,
                page = page }
            self:showPage()
        end)
    end)
end

function Web:failed(page, address, typed)
    if page.code == 404 or page.code == 410 then return self:missing(address) end
    if not page.retry then return say(page.error) end
    UIManager:show(ConfirmBox:new{
        text = page.error,
        ok_text = "Try again",
        ok_callback = function() self:open(address, typed) end,
    })
end

-- A dead link is not the end: the Wayback Machine may have it, or a search may.
function Web:missing(address)
    if Page.host(address) == "web.archive.org" then return say("There is no old copy of that page either.") end
    local dialog
    local function button(label, action)
        return {{ text = label, callback = function()
            UIManager:close(dialog)
            if action then action() end
        end }}
    end
    local words = url.unescape(address):gsub("[?#].*$", ""):gsub("/+$", ""):match("([^/]+)$") or ""
    words = Page.host(address) .. " " .. words:gsub("%.%w+$", ""):gsub("[%-_%+]", " ")
    dialog = ButtonDialog:new{
        title = "This page no longer exists\n\n" .. Page.host(address),
        title_align = "center",
        buttons = {
            button("Open an old copy", function() self:open(Page.oldCopy(address)) end),
            button("Search the web for it", function() self:open(WEB_SEARCH:format(url.escape(words))) end),
            button("Close"),
        },
    }
    UIManager:show(dialog)
end

-- Keep the page we are leaving, so that going back is instant and lands on the
-- same spot. Only the last few keep their text, to save memory.
function Web:remember()
    if not self.current then return end
    if self.viewer then self.current.place = self.viewer.scroller.htmlbox_widget.page_number end
    table.insert(self.history, self.current)
    local old = self.history[#self.history - KEPT]
    if old then old.page = nil end
end

function Web:showPage()
    local old = self.viewer
    self.viewer = Viewer:new{ page = self.current.page, web = self, title = self.current.title,
        place = self.current.place }
    if old then UIManager:close(old) end
    UIManager:show(self.viewer, "full")
end

function Web:back()
    local last = table.remove(self.history)
    if last and last.page then
        self.current = last
        return self:showPage()
    elseif last then
        self.current = nil
        return self:open(last.address)
    end
    if self.viewer then UIManager:close(self.viewer) end
    self.viewer, self.current = nil, nil
    if self.stale then
        self.stale = nil
        self:showSites()
    end
end

function Web:offer(page)
    local size = page.size and ("\n" .. util.getFriendlySize(page.size)) or ""
    UIManager:show(ConfirmBox:new{
        text = "Download this book?\n\n" .. page.book .. size,
        ok_text = "Download",
        ok_callback = function() self:download(page) end,
    })
end

function Web:download(page)
    Trapper:wrap(function()
        local note = InfoMessage:new{ text = "Downloading " .. page.book .. "…\n\nTap to cancel." }
        UIManager:show(note)
        UIManager:forceRePaint()
        local part = Books.folder() .. "/.download.part"
        local done, result = Trapper:dismissableRunInSubprocess(function()
            local ok, answer = pcall(Page.fetch, page.address, part)
            return ok and answer or { error = "The download failed" }
        end, note)
        UIManager:close(note)
        if not done or not result or not result.book then
            os.remove(part)
            if done then
                result = result or { error = "The download failed", retry = true }
                if result.retry then
                    UIManager:show(ConfirmBox:new{ text = result.error, ok_text = "Try again",
                        ok_callback = function() self:download(page) end })
                else
                    say(result.error)
                end
            end
            return
        end
        local file = Books.freePath(result.book)
        if not os.rename(part, file) then
            os.remove(part)
            return say("Could not save the book")
        end
        local dialog
        dialog = ButtonDialog:new{
            title = "Saved to Books\n\n" .. Books.title(file),
            title_align = "center",
            buttons = {{
                { text = "Keep browsing", callback = function() UIManager:close(dialog) end },
                { text = "Read now", callback = function()
                    UIManager:close(dialog)
                    self:close()
                    self.plugin:open(file)
                end },
            }},
        }
        UIManager:show(dialog)
    end)
end

function Web:bookmark()
    if not self.current then return end
    local marks = bookmarks()
    for _, mark in ipairs(marks) do
        if mark.address == self.current.address then return say("Already saved.") end
    end
    table.insert(marks, { title = self.current.title, address = self.current.address })
    G_reader_settings:saveSetting("simplehome_bookmarks", marks)
    say("Saved. You will find it on the Web page.")
    self.stale = true
end

function Web:unbookmark(index)
    local marks = bookmarks()
    UIManager:show(ConfirmBox:new{
        text = "Remove this saved page?\n\n" .. marks[index].title,
        ok_text = "Remove",
        ok_callback = function()
            table.remove(marks, index)
            G_reader_settings:saveSetting("simplehome_bookmarks", marks)
            self:showSites()
        end,
    })
end

function Web:close()
    if self.viewer then UIManager:close(self.viewer) end
    if self.sites then UIManager:close(self.sites) end
    self.viewer, self.sites, self.current, self.history = nil, nil, nil, {}
    if self.wifi_by_us then
        self.wifi_by_us = nil
        if not require("sh_share").isOn() then NetworkMgr:turnOffWifi() end
    end
end

return Web
