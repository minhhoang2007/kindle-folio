-- Fetching pages, and turning them into light HTML that e-ink can show quickly.

local http = require("socket.http")
local rapidjson = require("rapidjson")
local socket = require("socket")
local socketutil = require("socketutil")
local url = require("socket.url")
local util = require("util")

local unpackGzip = require("sh_gzip")

local Page = {}

local AGENT = "Mozilla/5.0 (X11; Linux armv7l; Kindle) Folio/0.2"
local MAX_PAGE = 3 * 1024 * 1024
local MAX_SHOWN = 300 * 1024
local MAX_REDIRECTS = 8

local BOOK_EXT = { epub = true, pdf = true, mobi = true, azw3 = true, azw = true, fb2 = true,
    djvu = true, cbz = true, cbr = true, rtf = true, docx = true, chm = true }
local BOOK_MIME = {
    ["application/epub+zip"] = "epub", ["application/pdf"] = "pdf",
    ["application/x-mobipocket-ebook"] = "mobi", ["application/vnd.amazon.ebook"] = "azw",
    ["application/x-mobi8-ebook"] = "azw3", ["image/vnd.djvu"] = "djvu",
    ["application/x-fictionbook+xml"] = "fb2", ["application/vnd.comicbook+zip"] = "cbz",
}

function Page.extension(address)
    local path = (address:gsub("[?#].*$", ""))
    local ext = path:match("%.(%w+)$")
    return ext and ext:lower()
end

function Page.isBook(address)
    return BOOK_EXT[Page.extension(address) or ""] or false
end

local function decode(text) return (url.unescape(text)) end

-- An address as it should go over the wire: no #part, and nothing unescaped.
function Page.clean(address)
    address = address:gsub("#.*$", ""):gsub("^%s+", ""):gsub("%s+$", ""):gsub("[\r\n\t]", "")
    address = address:gsub("%%(%x?%x?)", function(hex) return #hex < 2 and "%25" .. hex or nil end)
    return (address:gsub('[%c "<>\\^`{|}\127-\255]', function(c) return string.format("%%%02X", c:byte()) end))
end

function Page.host(address)
    return ((address:match("^%a+://([^/?#:]+)") or ""):lower():gsub("^www%.", ""))
end

local function fileName(address, headers, kind)
    local given = headers["content-disposition"]
    local name = given and (given:match('filename="([^"]+)"') or given:match("filename=([^;]+)"))
    name = name or decode((address:gsub("[?#].*$", ""))):match("([^/]+)/*$") or "book"
    if not BOOK_EXT[Page.extension(name) or ""] and kind then name = name .. "." .. kind end
    return name
end

-- What a file is, from its first bytes. Servers often mislabel books.
local function sniff(head)
    if head:sub(1, 5) == "%PDF-" then return "pdf" end
    if head:sub(1, 4) == "PK\3\4" and head:find("application/epub+zip", 1, true) then return "epub" end
    if head:sub(61, 68) == "BOOKMOBI" then return "mobi" end
    if head:sub(1, 8) == "AT&TFORM" then return "djvu" end
end

local function mimeOf(headers)
    return (headers["content-type"] or "text/html"):lower():match("^[^;%s]+") or "text/html"
end

-- The name to save a book under, or nil when the answer is not a book.
local function bookName(address, headers, kind)
    local mime = mimeOf(headers)
    kind = kind or BOOK_MIME[mime]
    if kind then return fileName(address, headers, kind) end
    if mime == "text/html" then return end
    local name = fileName(address, headers)
    if Page.isBook(address) or Page.isBook(name) then return name end
end

local UNREADABLE = { image = true, video = true, audio = true, font = true }
local function unreadable(headers)
    local mime = mimeOf(headers)
    return UNREADABLE[mime:match("^%a+")] and mime ~= "image/vnd.djvu" or mime:find("zip", 1, true)
        or mime:find("compressed", 1, true)
end

local NOT_A_PAGE = "The Kindle cannot open that kind of file"

local function explain(code)
    code = tostring(code)
    if code:find("certificate") then
        return "That site's security certificate did not check out. If every site says this, check the Kindle's date."
    elseif code:find("timeout") or code == "wantread" or code == "wantwrite" then
        return "The site took too long to answer"
    elseif code:find("host") or code:find("resol") or code:find("[Nn]ame") then
        return "Could not find that site. Check the address and the Wi-Fi."
    end
    return "Could not reach that site (" .. code .. ")"
end

local REFUSED = {
    [401] = "That page needs a login", [402] = "That page is for subscribers",
    [403] = "That site does not let this browser in", [404] = "Page not found", [410] = "That page is gone",
    [429] = "That site is busy. Try again in a minute.", [451] = "That page is not available here",
}

local function keepCookies(jar, address, given)
    if not given then return end
    local host = Page.host(address)
    jar[host] = jar[host] or {}
    for name, value in ("," .. given):gmatch(",%s*([^=;,%s]+)=([^;,]*)") do jar[host][name] = value end
end

local function cookiesFor(jar, address)
    local pairs_ = {}
    for name, value in pairs(jar[Page.host(address)] or {}) do table.insert(pairs_, name .. "=" .. value) end
    return #pairs_ > 0 and table.concat(pairs_, "; ") or nil
end

-- Fetch an address. HTML and text come back in `body`. A book is written to
-- `save_to` when given, and otherwise only announced through `book`.
-- `retry` is set on errors that may go away by themselves.
function Page.fetch(address, save_to, accept)
    local jar, tries = {}, 0
    address = Page.clean(address)
    local hops = 0
    while hops < MAX_REDIRECTS do
        local chunks, size, head, file = {}, 0, "", nil
        local problem, kind, seen, stopped
        local function sink(chunk)
            if not chunk then return 1 end
            size = size + #chunk
            if #head < 100 then head = head .. chunk:sub(1, 100) end
            if file then
                if file:write(chunk) then return 1 end
                problem = "The Kindle is full"
                return nil, problem
            end
            kind = kind or (size >= 68 and sniff(head)) or nil
            if kind then return nil, "book" end
            table.insert(chunks, chunk)
            if size > MAX_PAGE then
                problem = "That page is too big"
                return nil, problem
            end
            return 1
        end
        if save_to then
            file = io.open(save_to, "wb")
            if not file then return { error = "Cannot write to the books folder" } end
        end
        socketutil:set_timeout(15, save_to and 1800 or 45)
        local ok, code, headers = http.request{
            url = address,
            method = "GET",
            redirect = false,
            sink = sink,
            headers = {
                ["User-Agent"] = AGENT,
                ["Accept"] = accept or "text/html,application/xhtml+xml,*/*;q=0.8",
                ["Accept-Language"] = "en,vi;q=0.8",
                ["Accept-Encoding"] = unpackGzip and not save_to and "gzip" or "identity",
                ["Cookie"] = cookiesFor(jar, address),
            },
            -- Stop before the body when it is a book or something unreadable.
            response_headers = function(status, answer)
                seen = answer
                if save_to or status < 200 or status >= 300 then return end
                stopped = bookName(address, answer) or unreadable(answer)
                return stopped and true or nil
            end,
        }
        socketutil:reset_timeout()
        if file then file:close() end
        headers = type(headers) == "table" and headers or seen or {}

        if kind and not save_to then
            return { address = address, book = fileName(address, headers, kind),
                size = tonumber(headers["content-length"]) }
        end
        if not ok or type(code) ~= "number" then
            if problem then return { error = problem } end
            -- Right after Wi-Fi wakes up, addresses often cannot be looked up yet.
            tries = tries + 1
            if tries > 2 or tostring(code):find("certificate") or tostring(code):find("timeout") then
                return { error = explain(code), retry = true, unreachable = not seen }
            end
            socket.sleep(tries)
        elseif code >= 300 and code < 400 and headers.location then
            keepCookies(jar, address, headers["set-cookie"])
            address = Page.clean(url.absolute(address, Page.clean(headers.location)))
            if not address:match("^https?://") then return { error = "That link opens in an app, not a browser" } end
            hops = hops + 1
        elseif code >= 300 then
            if address:find("^https://api%.github%.com") and (code == 403 or code == 429) then
                return { error = "GitHub allows 60 requests an hour. Try again later.", limited = true }
            end
            return { error = REFUSED[code] or code >= 500 and "That site is having trouble. Try again later."
                or ("The site answered " .. code), code = code, retry = code == 429 or code >= 500 }
        else
            local mime = mimeOf(headers)
            local name = bookName(address, headers, sniff(head))
            if name then
                local expected = tonumber(headers["content-length"])
                if save_to and expected and expected ~= size then
                    return { error = "The download was cut short", retry = true }
                end
                return { address = address, book = name, size = expected or (save_to and size) or nil }
            end
            if unreadable(headers) then return { error = NOT_A_PAGE } end
            local body = table.concat(chunks)
            if body:sub(1, 2) == "\31\139" then
                body = unpackGzip and unpackGzip(body, MAX_PAGE)
                if not body then return { error = NOT_A_PAGE } end
            end
            if save_to then
                local f = io.open(save_to, "rb")
                body = f:read(MAX_PAGE) or ""
                f:close()
            end
            -- Some download buttons lead to a page that forwards to the file.
            local forward = body:match('<[Mm][Ee][Tt][Aa][^>]-[Rr]efresh[^>]->')
            forward = forward and forward:match('[Uu][Rr][Ll]=%s*[\'"]?([^\'">]+)')
            forward = forward and Page.clean(url.absolute(address, util.htmlEntitiesToUtf8(forward)))
            if forward and forward ~= address and (save_to or #body < 4000 or Page.isBook(forward)) then
                keepCookies(jar, address, headers["set-cookie"])
                address = forward
                hops = hops + 1
            elseif save_to then
                return { error = "That link is a page, not a book", page = address }
            else
                return { address = address, body = body, mime = mime,
                    charset = (headers["content-type"] or ""):lower():match("charset=[\"']?([%w%-_]+)") }
            end
        end
    end
    return { error = "That site keeps sending us in circles" }
end

-- Text encoding ---------------------------------------------------------------

local CP1252 = {}
for i, code in ipairs({ 0x20AC, 0x81, 0x201A, 0x192, 0x201E, 0x2026, 0x2020, 0x2021, 0x2C6, 0x2030, 0x160, 0x2039,
    0x152, 0x8D, 0x17D, 0x8F, 0x90, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0x2DC, 0x2122,
    0x161, 0x203A, 0x153, 0x9D, 0x17E, 0x178 }) do
    CP1252[string.char(127 + i)] = util.unicodeCodepointToUtf8(code)
end
for code = 0xA0, 0xFF do CP1252[string.char(code)] = util.unicodeCodepointToUtf8(code) end

local UTF8 = { "^[\194-\223][\128-\191]", "^\224[\160-\191][\128-\191]", "^[\225-\239][\128-\191][\128-\191]",
    "^\240[\144-\191][\128-\191][\128-\191]", "^[\241-\244][\128-\191][\128-\191][\128-\191]" }

-- Old pages are often not UTF-8, and one bad byte would upset the page viewer.
function Page.toUtf8(body, charset)
    charset = charset or body:sub(1, 2048):lower():match("<meta[^>]-charset=[\"']?([%w%-_]+)")
    body = body:gsub("^\239\187\191", ""):gsub("%z", "")
    if charset and (charset:find("^iso%-8859%-1") or charset:find("1252") or charset == "latin1") then
        return (body:gsub("[\128-\255]", CP1252))
    end
    return (body:gsub("[\128-\255]+", function(run)
        local position, fixed = 1, nil
        while position <= #run do
            local stop
            for _, shape in ipairs(UTF8) do
                stop = select(2, run:find(shape, position))
                if stop then break end
            end
            if not stop then
                fixed = fixed or { run:sub(1, position - 1) }
                table.insert(fixed, CP1252[run:sub(position, position)])
                stop = position
            elseif fixed then
                table.insert(fixed, run:sub(position, stop))
            end
            position = stop + 1
        end
        return fixed and table.concat(fixed)
    end))
end

-- HTML clean-up -------------------------------------------------------------

local function set(words)
    local found = {}
    for word in words:gmatch("%w+") do found[word] = true end
    return found
end

local DROP = set("script style noscript svg iframe template head button select video audio canvas object dialog textarea")
local FURNITURE = set("nav footer aside")
local KEEP = set([[p div br hr h1 h2 h3 h4 h5 h6 ul ol li dl dt dd table tr td th thead tbody
    blockquote pre code b strong i em u sub sup a span section article main header footer nav
    figure figcaption cite small]])

local function anyCase(word)
    return (word:gsub("%a", function(c) return "[" .. c:lower() .. c:upper() .. "]" end))
end

local function dropElement(html, tag)
    local open, close = "<" .. anyCase(tag) .. "[%s>/]", "</" .. anyCase(tag) .. "%s*>"
    local out, position = {}, 1
    while true do
        local from = html:find(open, position)
        if not from then break end
        table.insert(out, html:sub(position, from - 1))
        local _, to = html:find(close, from)
        if not to then
            -- Never closed: skip just the tag.
            to = html:find(">", from, true) or #html
        end
        position = to + 1
    end
    table.insert(out, html:sub(position))
    return table.concat(out)
end

function Page.escape(text)
    return (tostring(text or ""):gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;")
        :gsub('"', "&quot;"))
end

local function visible(html)
    return #(html:gsub("<[^>]*>", ""):gsub("&%w+;", " "):gsub("%s+", ""))
end

-- Patterns are built once: this runs for every link.
local ATTRIBUTE = {}
for _, name in ipairs({ "href", "alt" }) do
    local start = "%f[%w%-_:]" .. anyCase(name) .. "%s*=%s*"
    ATTRIBUTE[name] = { start .. '"([^"]*)"', start .. "'([^']*)'", start .. "([^%s>\"']+)" }
end
local function attribute(rest, name)
    for _, pattern in ipairs(ATTRIBUTE[name]) do
        local value = rest:match(pattern)
        if value then return value end
    end
end

local SOCIAL = { ["facebook.com"] = true, ["twitter.com"] = true, ["x.com"] = true, ["bsky.app"] = true,
    ["linkedin.com"] = true, ["pinterest.com"] = true, ["reddit.com"] = true, ["toot.kytta.dev"] = true,
    ["t.me"] = true, ["api.whatsapp.com"] = true }
local function isSharing(href)
    return SOCIAL[Page.host(href)] and (href:find("[sS]hare") or href:find("/intent") or href:find("/submit")
        or href:find("/pin/create") or href:find("[?&]text=")) and true or false
end

-- Old copies come through the Wayback Machine, but their links are the original ones.
local function original(address)
    return address:match("^https?://web%.archive%.org/web/%d+id_/(https?:.+)$") or address
end

function Page.oldCopy(address) return "https://web.archive.org/web/2id_/" .. address end

-- Where an element that starts just before `position` ends, counting nested ones.
local function skipNested(lower, tag, position)
    local depth, open, close = 1, "<" .. tag .. "%f[%s/>]", "</" .. tag .. "%s*>"
    while true do
        local _, stop = lower:find(close, position)
        if not stop then return end
        local inner, inner_stop = lower:find(open, position)
        if inner and inner < stop then
            depth, position = depth + 1, inner_stop + 1
        else
            depth, position = depth - 1, stop + 1
            if depth == 0 then return position end
        end
    end
end

-- One pass over html[from..to]. Without `everything`, menus and footers go too.
-- Returns light HTML, and how much text is in it.
local function clean(html, lower, base, from, to, everything)
    local out, n, text_size, size = {}, 0, 0, 0
    local link, alt, linked  -- the open link: its place in `out`, a picture's name, has text
    local pre = 0
    local position = from
    local function put(piece) n = n + 1 out[n] = piece size = size + #piece end
    local function closeLink()
        if linked then
            put("</a>")
        elseif alt then
            put(alt .. "</a>")
        else
            for i = link, n do out[i] = "" end
        end
        link, alt, linked = nil, nil, nil
    end
    while position <= to do
        local lt = html:find("<", position, true)
        if not lt or lt > to then lt = to + 1 end
        if lt > position then
            local words = html:sub(position, lt - 1)
            if pre == 0 then words = words:gsub("%s+", " ") end
            if words == " " then
                if out[n] ~= " " then put(words) end
            else
                put(words)
                text_size = text_size + #words
                linked = true
            end
        end
        if lt > to then break end
        if size > MAX_SHOWN then
            if link then closeLink() end
            put("<p><i>(page cut short)</i></p>")
            break
        end
        local slash, tag, rest, after = html:match("^<(/?)(%a[%w:%-]*)([^>]*)>()", lt)
        if not tag then
            if html:sub(lt, lt + 3) == "<!--" then
                local _, stop = html:find("-->", lt + 4, true)
                after = (stop or to) + 1
            elseif html:find("^<[!?/]", lt) then
                after = (html:find(">", lt, true) or to) + 1
            else
                put("&lt;")
                after = lt + 1
            end
            position = after
        else
            tag = tag:lower()
            position = after
            if slash == "/" then
                if tag == "a" then
                    if link then closeLink() end
                elseif KEEP[tag] then
                    if tag == "pre" and pre > 0 then pre = pre - 1 end
                    -- An element that turned out empty goes away again.
                    local last = n
                    while last > 0 and (out[last] == " " or out[last] == "") do last = last - 1 end
                    if out[last] == "<" .. tag .. ">" and tag ~= "td" and tag ~= "th" then
                        out[last] = ""
                    else
                        put("</" .. tag .. ">")
                    end
                end
            elseif DROP[tag] then
                if rest:sub(-1) ~= "/" or tag ~= "svg" then
                    local _, stop = lower:find("</" .. tag .. "%s*>", after)
                    if stop then position = stop + 1 end
                end
            elseif tag == "form" then
                -- Search boxes go, but some sites wrap the whole page in a form.
                local start, stop = lower:find("</form%s*>", after)
                if start and visible(html:sub(after, start - 1)) < 1500 then position = stop + 1 end
            elseif rest:find("display:%s*none") then
                if tag ~= "input" and tag ~= "img" then position = skipNested(lower, tag, after) or after end
            elseif FURNITURE[tag] and not everything and (skipNested(lower, tag, after) or 0) > 0 then
                local stop = skipNested(lower, tag, after)
                -- "Next page" often lives in a menu of its own.
                if not (rest:find("paginat") or lower:sub(after, stop):find('rel="next"', 1, true)) then
                    position = stop
                end
            elseif tag == "img" then
                -- What a picture shows, in case a link has nothing else in it.
                local name = link and not alt and attribute(rest, "alt")
                if name and name:find("%w") then alt = name:gsub("<", "&lt;") end
            elseif tag == "br" or tag == "hr" then
                put("<" .. tag .. "/>")
            elseif tag == "a" then
                if link then closeLink() end
                local href = attribute(rest, "href")
                if not href or href:find("^%s*#") or href:find("^%s*$") then
                    -- "Skip to content", "Permalink" and the like.
                    local _, stop = lower:find("^%s*skip to[^<]*</a>", after)
                    if not stop then _, stop = lower:find("^%s*permalink%s*</a>", after) end
                    if stop then position = stop + 1 end
                else
                    href = Page.clean(url.absolute(base, Page.clean(util.htmlEntitiesToUtf8(href))))
                    -- Mail, phone and app links lead nowhere on a Kindle, and nobody shares from one.
                    if href:find("^https?://") and not isSharing(href) then
                        put('<a href="' .. Page.escape(href) .. '">')
                        link, alt, linked = n, nil, nil
                    end
                end
            elseif KEEP[tag] then
                if tag == "pre" then pre = pre + 1 end
                put("<" .. tag .. ">")
            end
        end
    end
    if link then closeLink() end
    return table.concat(out), text_size
end

function Page.simplify(html, base)
    base = original(base)
    local lower = html:lower()
    local title = html:match("<[Tt][Ii][Tt][Ll][Ee][^>]*>(.-)</[Tt]") or ""
    title = util.htmlEntitiesToUtf8(title):gsub("%s+", " "):gsub("^ ", ""):gsub(" $", "")
    local declared = lower:match("<base%s()[^>]*>")
    declared = declared and attribute(html:match("^[^>]*", declared), "href")
    if declared then base = url.absolute(base, util.htmlEntitiesToUtf8(declared)) end

    -- Just the part worth reading, when the page says which part that is.
    local from = lower:find("<main%f[%s>]")
    local to = from and select(2, lower:find("</main%s*>", from))
    if to then
        local result, size = clean(html, lower, base, from, to, true)
        if size > 300 then return result, title end
    end
    from = lower:find("<article%f[%s>]")
    if from and not lower:find("<article%f[%s>]", from + 1) then
        to = select(2, lower:find("</article%s*>", from))
        if to then
            local result, size = clean(html, lower, base, from, to)
            if size > 1500 then return result, title end
        end
    end
    local result, size = clean(html, lower, base, 1, #html)
    if size > 200 then return result, title end
    return (clean(html, lower, base, 1, #html, true)), title
end

-- GitHub --------------------------------------------------------------------
-- GitHub's own pages need JavaScript, so build small ones from its API.

local API = "https://api.github.com"

local function api(path, accept)
    local result = Page.fetch(API .. path, nil, accept or "application/vnd.github+json")
    if result.error then return nil, result end
    if accept then return result.body end
    local ok, data = pcall(rapidjson.decode, result.body or "")
    if not ok or type(data) ~= "table" then return nil, { error = "GitHub sent something unexpected" } end
    return data
end

local function link(address, text)
    return string.format('<a href="%s">%s</a>', Page.escape(address), Page.escape(text))
end

local function text(value) return type(value) == "string" and value or "" end

local function encodePath(path)
    return (path:gsub("[^%w%-%._~/]", function(c) return string.format("%%%02X", c:byte()) end))
end

local function searchPage(query)
    local data, problem = api("/search/repositories?per_page=30&q=" .. query)
    if not data then return problem end
    local out = {}
    for _, repo in ipairs(data.items or {}) do
        table.insert(out, string.format("<h3>%s</h3><div>%s</div><div><small>%d stars</small></div>",
            link("https://github.com/" .. repo.full_name, repo.full_name),
            Page.escape(text(repo.description)), repo.stargazers_count or 0))
    end
    if #out == 0 then table.insert(out, "<p>Nothing found.</p>") end
    return { html = table.concat(out), title = "GitHub search" }
end

local function folderPage(repo, ref, path)
    local query = ref and ("?ref=" .. ref) or ""
    local data, problem = api("/repos/" .. repo .. "/contents/" .. path .. query)
    if not data then return problem end
    if data.type then return { error = "That is a file, not a folder" } end
    table.sort(data, function(a, b)
        if (a.type == "dir") ~= (b.type == "dir") then return a.type == "dir" end
        return text(a.name):lower() < text(b.name):lower()
    end)
    local out = { "<h2>" .. Page.escape(repo .. (path ~= "" and "/" .. path or "")) .. "</h2>" }
    if path == "" then
        table.insert(out, "<p>" .. link("https://github.com/" .. repo .. "/releases", "Releases") .. "</p>")
    end
    table.insert(out, "<ul>")
    for _, entry in ipairs(data) do
        local name = text(entry.name) .. (entry.type == "dir" and "/" or "")
        local target = text(entry.html_url)
        if Page.isBook(name) and text(entry.download_url) ~= "" then target = entry.download_url end
        table.insert(out, "<li>" .. (target ~= "" and link(target, name) or Page.escape(name)) .. "</li>")
    end
    table.insert(out, "</ul>")
    local readme = api("/repos/" .. repo .. "/readme" .. (path ~= "" and "/" .. path or "") .. query,
        "application/vnd.github.html")
    if readme then
        local base = "https://github.com/" .. repo .. "/blob/" .. (ref or "HEAD") .. "/"
            .. (path ~= "" and path .. "/" or "")
        table.insert(out, "<hr/>" .. (Page.simplify(readme, base)))
    end
    return { html = table.concat(out), title = repo }
end

local function filePage(repo, ref, path)
    local raw = "https://raw.githubusercontent.com/" .. repo .. "/" .. ref .. "/" .. path
    if Page.isBook(path) then return Page.fetch(raw) end
    local name = decode(path):match("[^/]+$")
    if path:lower():match("%.md$") or path:lower():match("%.markdown$") or path:lower():match("%.rst$") then
        local body, problem = api("/repos/" .. repo .. "/contents/" .. path .. "?ref=" .. ref,
            "application/vnd.github.html")
        if not body then return problem end
        return { html = (Page.simplify(body, "https://github.com/" .. repo .. "/blob/" .. ref .. "/" .. path)),
            title = name }
    end
    local result = Page.fetch(raw)
    -- Readme files link to folders as if they were files.
    if result.code == 404 then return folderPage(repo, ref ~= "HEAD" and ref or nil, path) end
    if not result.body then return result end
    if result.body:find("%z") then return { error = "That file is not text or a book" } end
    return { html = "<pre>" .. Page.escape(result.body:sub(1, MAX_SHOWN)) .. "</pre>", title = name }
end

local function releasesPage(repo, tag)
    local data, problem = api("/repos/" .. repo .. "/releases" .. (tag and "/tags/" .. tag or "?per_page=10"))
    if not data then return problem end
    if tag then data = { data } end
    local out = { "<h2>" .. Page.escape(repo) .. " releases</h2>" }
    for _, release in ipairs(data) do
        local name = text(release.name) ~= "" and release.name or text(release.tag_name)
        table.insert(out, "<h3>" .. Page.escape(name) .. "</h3><ul>")
        for _, asset in ipairs(release.assets or {}) do
            table.insert(out, "<li>" .. link(text(asset.browser_download_url), text(asset.name)) .. "</li>")
        end
        table.insert(out, "</ul>")
    end
    if #data == 0 then table.insert(out, "<p>No releases.</p>") end
    return { html = table.concat(out), title = repo }
end

local NOT_USERS = { topics = true, explore = true, trending = true, settings = true, login = true,
    features = true, about = true, orgs = true, sponsors = true, marketplace = true, apps = true,
    search = true, collections = true, pricing = true, security = true, enterprise = true, solutions = true,
    resources = true, signup = true, notifications = true, events = true, contact = true, site = true }

local function github(address)
    local query = address:match("^https?://github%.com/search%?.-q=([^&#]+)")
    if query then return searchPage(query) end
    local path = address:match("^https?://w?w?w?%.?github%.com/([^?#]+)")
    if not path then return end
    path = path:gsub("/+$", "")
    local owner, name, rest = path:match("^([^/]+)/([^/]+)/?(.*)$")
    if not owner then
        if NOT_USERS[path] then return end
        local data, problem = api("/users/" .. path .. "/repos?per_page=60&sort=updated")
        if not data then return problem end
        local out = { "<h2>" .. Page.escape(path) .. "</h2><ul>" }
        for _, repo in ipairs(data) do
            table.insert(out, "<li>" .. link(text(repo.html_url), text(repo.name)) .. " "
                .. Page.escape(text(repo.description)) .. "</li>")
        end
        table.insert(out, "</ul>")
        return { html = table.concat(out), title = path }
    end
    if NOT_USERS[owner] then return end
    local repo = owner .. "/" .. name:gsub("%.git$", "")
    if rest == "" then return folderPage(repo, nil, "") end
    local kind, ref, inner = rest:match("^(%a+)/([^/]+)/?(.*)$")
    if kind == "tree" then return folderPage(repo, ref, encodePath(decode(inner))) end
    if (kind == "blob" or kind == "raw") and inner ~= "" then
        return filePage(repo, ref, encodePath(decode(inner)))
    end
    if rest == "releases" or rest == "releases/latest" then return releasesPage(repo) end
    local tag = rest:match("^releases/tag/(.+)$")
    if tag then return releasesPage(repo, tag) end
end

-- Wikipedia -----------------------------------------------------------------
-- Its API gives the bare article, which is much lighter than the web page.

-- Formulas arrive as MathML, which the page viewer cannot draw. Write them out
-- as text with raised and lowered characters.
local SPACED = {}
for sign in ("= ≠ ≤ ≥ < > &lt; &gt; + − ± ≈ ≡ ∼ ≅ ∈ ∉ ⊂ ⊆ ∪ ∩ → ↦ ⇒ ⇔ ⟹ ⟺ × ⊗ ⊕"):gmatch("%S+") do
    SPACED[sign] = true
end

local function grouped(part)
    return part:find("[ ,/]") and "(" .. part .. ")" or part
end

local MATH = {
    msup = function(c) return (c[1] or "") .. "<sup>" .. (c[2] or "") .. "</sup>" end,
    msub = function(c) return (c[1] or "") .. "<sub>" .. (c[2] or "") .. "</sub>" end,
    msubsup = function(c)
        return (c[1] or "") .. "<sub>" .. (c[2] or "") .. "</sub><sup>" .. (c[3] or "") .. "</sup>"
    end,
    mfrac = function(c) return grouped(c[1] or "") .. "/" .. grouped(c[2] or "") end,
    msqrt = function(c) return "√" .. grouped(table.concat(c)) end,
    mroot = function(c) return "<sup>" .. (c[2] or "") .. "</sup>√" .. grouped(c[1] or "") end,
    mtd = function(c) return table.concat(c) .. " " end,
    mtr = function(c) return table.concat(c) .. "<br/>" end,
    mspace = function() return " " end,
    mphantom = function() return "" end,
    annotation = function() return "" end,
    mo = function(c)
        local sign = table.concat(c)
        return SPACED[sign] and " " .. sign .. " " or sign == "," and ", " or sign
    end,
    mi = function(c)
        local name = table.concat(c)
        return name:find("^%a$") and "<i>" .. name .. "</i>" or name
    end,
}
MATH.munder, MATH.mover, MATH.munderover = MATH.msub, MATH.msup, MATH.msubsup

function Page.formula(mathml)
    local stack = {{ out = {} }}
    local function add(piece)
        if piece ~= "" then table.insert(stack[#stack].out, piece) end
    end
    for words, slash, tag, rest in (mathml .. "<end>"):gmatch("([^<]*)<(/?)([%w:%-]+)([^>]*)>") do
        -- Drop the invisible operators, such as "function application".
        words = util.htmlEntitiesToUtf8(words):gsub("\226\129[\160-\164]", ""):gsub("^%s+$", "")
        words = Page.escape(words)
        add(words)
        if slash == "/" then
            if #stack > 1 then
                local done = table.remove(stack)
                local combine = MATH[done.tag]
                -- Their children have fixed places, so an empty one still counts.
                local value = combine and combine(done.out) or table.concat(done.out)
                table.insert(stack[#stack].out, value)
            end
        elseif rest:sub(-1) == "/" then
            add(MATH[tag] and tag == "mspace" and " " or "")
        elseif tag ~= "end" then
            table.insert(stack, { tag = tag:gsub("%-xml$", ""), out = {} })
        end
    end
    while #stack > 1 do
        local rest = table.concat(table.remove(stack).out)
        add(rest)
    end
    return (table.concat(stack[1].out):gsub("  +", " "):gsub("^ ", ""):gsub(" $", ""))
end

local function wikiApi(lang, query)
    local result = Page.fetch("https://" .. lang .. ".wikipedia.org/w/api.php?format=json&formatversion=2&"
        .. query, nil, "application/json")
    if result.error then return nil, result end
    local ok, data = pcall(rapidjson.decode, result.body or "")
    if not ok or type(data) ~= "table" then return nil, { error = "Wikipedia sent something unexpected" } end
    if data.error then return nil, { error = "Wikipedia could not answer that", code = data.error.code } end
    return data
end

local function wikiSearch(lang, query)
    local data, problem = wikiApi(lang, "action=query&generator=search&gsrlimit=12&prop=extracts&exintro=1"
        .. "&explaintext=1&exsentences=2&exlimit=max&gsrsearch=" .. query)
    if not data then return problem end
    local pages = data.query and data.query.pages or {}
    table.sort(pages, function(a, b) return (a.index or 0) < (b.index or 0) end)
    local out = {}
    for _, page in ipairs(pages) do
        table.insert(out, "<h3>" .. link("https://" .. lang .. ".wikipedia.org/wiki/"
            .. url.escape((page.title:gsub(" ", "_"))), page.title)
            .. "</h3><div>" .. Page.escape(text(page.extract)) .. "</div>")
    end
    if #out == 0 then table.insert(out, "<p>Nothing found.</p>") end
    return { html = table.concat(out), title = "Wikipedia: " .. decode((query:gsub("+", " "))) }
end

-- Removes elements of one kind whose opening tag mentions a class. Not for nested ones.
local function dropClass(html, tag, class)
    return (html:gsub("<" .. tag .. '%f[%s][^>]-class="[^"]*%f[%w]' .. class .. '%f[^%w].-</' .. tag .. ">", ""))
end

-- The table of facts at the top of many articles, as simple lines.
local function takeFacts(html)
    local from = html:find('<table[^>]-class="[^"]*%f[%w]infobox%f[^%w]')
    if not from then return html, "" end
    local position, depth, to = from, 0, nil
    repeat
        local _, stop, slash = html:find("<(/?)table[^>]*>", position)
        if not stop then return html, "" end
        depth = depth + (slash == "/" and -1 or 1)
        position, to = stop + 1, stop
    until depth == 0
    local facts = {}
    for row in html:sub(from, to):gmatch("<tr[^>]*>(.-)</tr>") do
        local name, value = row:match("<th[^>]*>(.-)</th>%s*<td[^>]*>(.*)</td>")
        if name then
            value = value:gsub("</li>%s*<li[^>]*>", ", "):gsub("<br[^>]*>", ", "):gsub("</?[uod]l[^>]*>", "")
                :gsub("</?li[^>]*>", ""):gsub("</?div[^>]*>", " "):gsub("</?t[^>]*>", " ")
            table.insert(facts, "<li><b>" .. name:gsub("</?div[^>]*>", "") .. "</b>: " .. value .. "</li>")
        end
    end
    local list = #facts > 0 and "<h2>Facts</h2><ul>" .. table.concat(facts) .. "</ul>" or ""
    return html:sub(1, from - 1) .. html:sub(to + 1), list
end

local function wikiClean(html, address)
    html = dropElement(html, "style")
    html = dropElement(html, "figure")
    html = dropClass(html, "sup", "reference")
    html = dropClass(html, "ol", "references")
    for _, class in ipairs({ "shortdescription", "hatnote" }) do html = dropClass(html, "div", class) end
    -- Links to articles nobody has written yet.
    html = html:gsub('<a%s[^>]-redlink=1[^>]*>(.-)</a>', "%1")
    html = html:gsub('<%a+[^>]-class="[^"]*%f[%w]navbox%f[^%w].*$', "")
    html = html:gsub("<math[^>]*>(.-)</math>", Page.formula)
    local facts
    html, facts = takeFacts(html)
    return (Page.simplify(html, address)), (Page.simplify(facts, address))
end

-- An article opens on its introduction, with the other sections one tap away.
-- Whole articles can run to a megabyte, which is slow to fetch and to turn.
local HIDDEN = { References = true, Notes = true, Citations = true, Sources = true, Bibliography = true,
    ["External links"] = true, ["Further reading"] = true, ["Notes and references"] = true,
    ["Tham khảo"] = true, ["Chú thích"] = true, ["Liên kết ngoài"] = true, ["Đọc thêm"] = true }

local function wikiArticle(lang, name, section)
    local address = "https://" .. lang .. ".wikipedia.org/wiki/" .. name
    local ask = "action=parse&redirects=1&disableeditsection=1&disablelimitreport=1&page=" .. url.escape(decode(name))
    local toc, problem = wikiApi(lang, ask .. "&prop=tocdata")
    if not toc then
        -- No such article: show what comes closest.
        return problem.code == "missingtitle" and wikiSearch(lang, url.escape((decode(name):gsub("_", " ")))) or problem
    end
    local sections = {}
    for _, entry in ipairs((toc.parse.tocdata or {}).sections or {}) do
        local label = util.htmlEntitiesToUtf8((text(entry.line):gsub("<[^>]*>", "")))
        if entry.tocLevel == 1 and tostring(entry.index):match("^%d+$") and not HIDDEN[label] then
            table.insert(sections, { label = label, index = tostring(entry.index) })
        end
    end
    local data
    data, problem = wikiApi(lang, ask .. "&prop=text&section=" .. (section or "0"))
    if not data then return problem end
    local title = text(data.parse.title)
    local body, facts = wikiClean(text(data.parse.text), "https://" .. lang .. ".wikipedia.org/wiki/")
    local out = { body }
    if section then
        local following
        for i, entry in ipairs(sections) do
            if entry.index == section then following = sections[i + 1] end
        end
        table.insert(out, "<hr/>")
        if following then
            table.insert(out, "<p>Next: " .. link(address .. "?section=" .. following.index, following.label) .. "</p>")
        end
        table.insert(out, "<p>" .. link(address, "Back to the start of the article") .. "</p>")
    else
        table.insert(out, facts)
        if #sections > 0 then
            table.insert(out, "<h2>More in this article</h2><ul>")
            for _, entry in ipairs(sections) do
                table.insert(out, "<li>" .. link(address .. "?section=" .. entry.index, entry.label) .. "</li>")
            end
            table.insert(out, "</ul>")
        end
    end
    return { html = table.concat(out), title = title }
end

local function wikipedia(address)
    local lang, path = address:match("^https?://([%w%-]+)%.wikipedia%.org/([^#]+)")
    if not lang then lang, path = address:match("^https?://([%w%-]+)%.m%.wikipedia%.org/([^#]+)") end
    if not lang or lang == "www" then return end
    local query = path:match("^w/index%.php%?search=([^&]+)")
    if query then return wikiSearch(lang, query) end
    local name = path:match("^wiki/([^?]+)")
    -- Lists, files and help pages are fine as they are.
    if name and not name:match("^%a+:[^_%s]") then return wikiArticle(lang, name, path:match("[?&]section=(%d+)")) end
end

-- Web search ------------------------------------------------------------------

local function plain(html)
    return (html:gsub("<[^>]*>", ""):gsub("%s+", " "):gsub("^ ", ""):gsub(" $", ""))
end

-- DuckDuckGo wraps its results in a redirect.
local function unwrap(address)
    local wrapped = address:match("duckduckgo%.com/l/%?.-uddg=([^&]+)")
    return wrapped and decode(wrapped) or address
end

local function webSearch(address)
    local query = address:match("^https://html%.duckduckgo%.com/html/%?q=([^&]+)")
    if not query then return end
    local result = Page.fetch(address)
    if not result.body then return result end
    local body, out = Page.toUtf8(result.body, result.charset), {}
    local position = 1
    while true do
        local from, to, rest, name = body:find('<a%s([^>]-class="result__a"[^>]*)>(.-)</a>', position)
        if not from then break end
        position = to + 1
        local after = body:find('class="result__a"', position, true) or #body
        local about = body:sub(position, after):match('class="result__snippet"[^>]*>(.-)</a>')
        local target = unwrap(url.absolute(address, util.htmlEntitiesToUtf8(attribute(rest, "href") or "")))
        -- What is left on duckduckgo.com are adverts.
        if Page.host(target) ~= "duckduckgo.com" then
            table.insert(out, '<h3><a href="' .. Page.escape(Page.clean(target)) .. '">' .. plain(name) .. "</a></h3><div><small>"
                .. Page.escape(Page.host(target)) .. "</small></div><div>" .. plain(about or "") .. "</div>")
        end
    end
    if #out == 0 then
        if body:find("No%s+results") or body:find("no%-results") then
            table.insert(out, "<p>Nothing found. Try other words.</p>")
        else
            return { error = "The search site is not answering right now. Wait a minute, or search on one of the sites instead.",
                retry = true }
        end
    end
    return { html = table.concat(out), title = decode((query:gsub("+", " "))) }
end

-- Internet Archive ------------------------------------------------------------
-- Its pages need JavaScript, so list the files that can be read here.

local function archiveOrg(address)
    local id = address:match("^https?://w?w?w?%.?archive%.org/details/([^/?]+)")
    if not id then return end
    local result = Page.fetch("https://archive.org/metadata/" .. id, nil, "application/json")
    if result.error then return result end
    local ok, data = pcall(rapidjson.decode, result.body or "")
    if not ok or type(data) ~= "table" or type(data.metadata) ~= "table" then
        return { error = "The Internet Archive has nothing by that name" }
    end
    local about = data.metadata
    local title = text(about.title) ~= "" and about.title or id
    local out = { "<h2>" .. Page.escape(title) .. "</h2>" }
    if text(about.creator) ~= "" then table.insert(out, "<p>" .. Page.escape(about.creator) .. "</p>") end
    local files = {}
    for _, file in ipairs(type(data.files) == "table" and data.files or {}) do
        local name = text(file.name)
        if Page.isBook(name) and tostring(file.private) ~= "true" then
            local size = tonumber(file.size)
            table.insert(files, "<li>" .. link("https://archive.org/download/" .. id .. "/" .. encodePath(name), name)
                .. (size and " <small>" .. util.getFriendlySize(size) .. "</small>" or "") .. "</li>")
        end
    end
    if tostring(about["access-restricted-item"]) == "true" then
        table.insert(out, "<p>This one can only be borrowed on the website.</p>")
    elseif #files > 0 then
        table.insert(out, "<h3>Download</h3><ul>" .. table.concat(files) .. "</ul>")
    else
        table.insert(out, "<p>No books to download here.</p>")
    end
    if text(about.description) ~= "" then
        table.insert(out, "<hr/><div>" .. (Page.simplify(about.description, address)) .. "</div>")
    end
    return { html = table.concat(out), title = title }
end

-- One call for the browser: returns {html, title, address}, {book, size, address} or {error}.
function Page.load(address)
    address = Page.clean(unwrap(address))
    local result = github(address)
    -- GitHub's own page is clumsy, but better than nothing.
    if result and (result.limited or result.code == 404) then result = nil end
    result = result or wikipedia(address) or webSearch(address) or archiveOrg(address)
    if not result then
        result = Page.fetch(address)
        if result.body then
            local body = result.body
            body = Page.toUtf8(body, result.charset)
            if result.mime:find("html") or result.mime:find("xml") then
                result.html, result.title = Page.simplify(body, result.address)
                if visible(result.html) < 40 and body:find("<[Ss][Cc][Rr][Ii][Pp][Tt]") then
                    return { error = "That site only works in a full browser" }
                end
            elseif result.mime:find("^text/") or result.mime:find("json") then
                result.html = "<pre>" .. Page.escape(body:sub(1, MAX_SHOWN):gsub("[\192-\255][\128-\191]*$", "")) .. "</pre>"
                result.title = result.address
            else
                return { error = NOT_A_PAGE }
            end
            result.body = nil
        end
    end
    result.address = result.address or address
    return result
end

return Page
