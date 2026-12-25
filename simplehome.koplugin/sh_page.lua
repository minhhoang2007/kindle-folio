-- Fetching pages, and turning them into light HTML that e-ink can show quickly.

local http = require("socket.http")
local ltn12 = require("ltn12")
local rapidjson = require("rapidjson")
local socketutil = require("socketutil")
local url = require("socket.url")
local util = require("util")

local Page = {}

local AGENT = "Mozilla/5.0 (Linux; Kindle) SimpleHome/0.1"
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

local function fileName(address, headers, kind)
    local given = headers["content-disposition"]
    local name = given and (given:match('filename="([^"]+)"') or given:match("filename=([^;]+)"))
    name = name or decode((address:gsub("[?#].*$", ""))):match("([^/]+)/*$") or "book"
    if not BOOK_EXT[Page.extension(name) or ""] and kind then name = name .. "." .. kind end
    return name
end

-- Fetch an address. HTML and text come back in `body`. A book is written to
-- `save_to` when given, and otherwise only announced through `book`.
function Page.fetch(address, save_to, accept)
    for _ = 1, MAX_REDIRECTS do
        local chunks, size, file, headers_seen = {}, 0, nil, nil
        local problem
        local function sink(chunk)
            if not chunk then return 1 end
            size = size + #chunk
            if file then
                return file:write(chunk) and 1 or nil, "The Kindle is full"
            end
            table.insert(chunks, chunk)
            if size > MAX_PAGE and not save_to then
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
        local method = "GET"
        if not save_to and Page.isBook(address) then method = "HEAD" end
        local ok, code, headers = http.request{
            url = address,
            method = method,
            redirect = false,
            sink = sink,
            headers = {
                ["User-Agent"] = AGENT,
                ["Accept"] = accept or "text/html,application/xhtml+xml,*/*;q=0.8",
                ["Accept-Encoding"] = "identity",
            },
        }
        socketutil:reset_timeout()
        if file then file:close() end
        headers_seen = type(headers) == "table" and headers or {}

        if not ok or type(code) ~= "number" then
            return { error = problem or ("Could not open the page (" .. tostring(code) .. ")") }
        end
        local location = headers_seen.location
        if code >= 300 and code < 400 and location then
            address = url.absolute(address, location)
        elseif code >= 400 then
            if code == 403 and address:find("^https://api%.github%.com") then
                return { error = "GitHub allows 60 requests an hour. Try again later." }
            end
            return { error = code == 404 and "Page not found" or ("The site answered " .. code) }
        else
            local mime = (headers_seen["content-type"] or "text/html"):lower():match("^[^;%s]+")
            local kind = BOOK_MIME[mime]
            local attached = (headers_seen["content-disposition"] or ""):find("attachment")
            if kind or (mime ~= "text/html" and (Page.isBook(address) or
                    (attached and Page.isBook(fileName(address, headers_seen))))) then
                local expected = tonumber(headers_seen["content-length"])
                if save_to and expected and expected ~= size then
                    return { error = "The download was cut short" }
                end
                return { address = address, book = fileName(address, headers_seen, kind),
                    size = expected or (save_to and size) or nil }
            end
            local body = table.concat(chunks)
            if save_to then
                local f = io.open(save_to, "rb")
                body = f:read(MAX_PAGE) or ""
                f:close()
            end
            -- Some download buttons lead to a page that forwards to the file.
            local forward = body:match('<[Mm][Ee][Tt][Aa][^>]-[Rr]efresh[^>]->')
            forward = forward and forward:match('[Uu][Rr][Ll]=%s*[\'"]?([^\'">]+)')
            if forward and (save_to or #body < 4000) then
                address = url.absolute(address, util.htmlEntitiesToUtf8(forward))
            elseif save_to then
                return { error = "That link is a page, not a book", page = address }
            elseif method == "HEAD" then
                return Page.fetchPage(address, accept)
            else
                return { address = address, body = body, mime = mime }
            end
        end
    end
    return { error = "Too many redirects" }
end

-- A plain GET for a page whose address only looks like a book.
function Page.fetchPage(address, accept)
    local separator = address:find("?", 1, true) and "&" or "?"
    return Page.fetch(address .. separator .. "view=page", nil, accept)
end

-- HTML clean-up -------------------------------------------------------------

local DROP = { "script", "style", "noscript", "svg", "iframe", "template", "head", "form",
    "button", "select", "video", "audio", "canvas", "object", "dialog" }
local KEEP = {}
for tag in ([[p div br hr h1 h2 h3 h4 h5 h6 ul ol li dl dt dd table tr td th thead tbody
    blockquote pre code b strong i em u sub sup a span section article main header footer nav
    figure figcaption cite small]]):gmatch("%w+") do
    KEEP[tag] = true
end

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

function Page.simplify(html, base)
    local title = html:match("<[Tt][Ii][Tt][Ll][Ee][^>]*>(.-)</[Tt]") or ""
    title = util.htmlEntitiesToUtf8(title):gsub("%s+", " "):gsub("^ ", ""):gsub(" $", "")
    html = html:gsub("<!%-%-.-%-%->", "")
    for _, tag in ipairs(DROP) do html = dropElement(html, tag) end
    html = html:gsub("<([/!?]?)([%w:]*)([^>]*)>", function(slash, tag, rest)
        tag = tag:lower()
        if not KEEP[tag] or slash == "!" or slash == "?" then return "" end
        if slash == "/" then return "</" .. tag .. ">" end
        if tag == "br" or tag == "hr" then return "<" .. tag .. "/>" end
        if tag ~= "a" then return "<" .. tag .. ">" end
        local href = rest:match('[Hh][Rr][Ee][Ff]%s*=%s*"([^"]*)"')
            or rest:match("[Hh][Rr][Ee][Ff]%s*=%s*'([^']*)'")
            or rest:match("[Hh][Rr][Ee][Ff]%s*=%s*([^%s>]+)")
        if not href or href:match("^%s*#") or href:lower():match("^%s*javascript:")
                or href:lower():match("^%s*mailto:") then
            return "<a>"
        end
        href = util.htmlEntitiesToUtf8(href):gsub("^%s+", ""):gsub("%s+$", "")
        return '<a href="' .. Page.escape(url.absolute(base, href)) .. '">'
    end)
    -- Links that only wrapped a picture are dead weight now.
    html = html:gsub('<a href="[^"]*">%s*</a>', ""):gsub("<a>(.-)</a>", "%1")
    for _ = 1, 3 do
        html = html:gsub("<(%w+)>%s*</(%w+)>", function(a, b)
            if a == b and a ~= "td" and a ~= "th" then return "" end
        end)
    end
    if #html > MAX_SHOWN then
        html = html:sub(1, MAX_SHOWN):gsub("<[^>]*$", "") .. "<p><i>(page cut short)</i></p>"
    end
    return html, title
end

-- GitHub --------------------------------------------------------------------
-- GitHub's own pages need JavaScript, so build small ones from its API.

local API = "https://api.github.com"

local function api(path, accept)
    local result = Page.fetch(API .. path, nil, accept or "application/vnd.github+json")
    if result.error then return nil, result.error end
    if accept then return result.body end
    local ok, data = pcall(rapidjson.decode, result.body or "")
    if not ok or type(data) ~= "table" then return nil, "GitHub sent something unexpected" end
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
    if not data then return { error = problem } end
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
    if not data then return { error = problem } end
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
        table.insert(out, "<li>" .. link(target, name) .. "</li>")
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
        if not body then return { error = problem } end
        return { html = (Page.simplify(body, "https://github.com/" .. repo .. "/blob/" .. ref .. "/" .. path)),
            title = name }
    end
    local result = Page.fetch(raw)
    if not result.body then return result end
    if result.body:find("%z") then return { error = "That file is not text or a book" } end
    return { html = "<pre>" .. Page.escape(result.body:sub(1, MAX_SHOWN)) .. "</pre>", title = name }
end

local function releasesPage(repo)
    local data, problem = api("/repos/" .. repo .. "/releases?per_page=10")
    if not data then return { error = problem } end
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
    features = true, about = true, orgs = true, sponsors = true, marketplace = true, apps = true }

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
        if not data then return { error = problem } end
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

local WIKI_ERROR = { missingtitle = "Wikipedia has no page with that name" }

local function wikiApi(lang, query)
    local result = Page.fetch("https://" .. lang .. ".wikipedia.org/w/api.php?format=json&formatversion=2&"
        .. query, nil, "application/json")
    if result.error then return nil, result.error end
    local ok, data = pcall(rapidjson.decode, result.body or "")
    if not ok or type(data) ~= "table" then return nil, "Wikipedia sent something unexpected" end
    if data.error then return nil, WIKI_ERROR[data.error.code] or "Wikipedia could not answer that" end
    return data
end

local function wikiSearch(lang, query)
    local data, problem = wikiApi(lang, "action=query&generator=search&gsrlimit=12&prop=extracts&exintro=1"
        .. "&explaintext=1&exsentences=2&exlimit=max&gsrsearch=" .. query)
    if not data then return { error = problem } end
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
    if not toc then return { error = problem } end
    local sections = {}
    for _, entry in ipairs((toc.parse.tocdata or {}).sections or {}) do
        local label = util.htmlEntitiesToUtf8((text(entry.line):gsub("<[^>]*>", "")))
        if entry.tocLevel == 1 and tostring(entry.index):match("^%d+$") and not HIDDEN[label] then
            table.insert(sections, { label = label, index = tostring(entry.index) })
        end
    end
    local data
    data, problem = wikiApi(lang, ask .. "&prop=text&section=" .. (section or "0"))
    if not data then return { error = problem } end
    local title = text(data.parse.title)
    local body, facts = wikiClean(text(data.parse.text), address)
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
    local lang, path = address:match("^https?://(%w+)%.wikipedia%.org/([^#]+)")
    if not lang then lang, path = address:match("^https?://(%w+)%.m%.wikipedia%.org/([^#]+)") end
    if not lang or lang == "www" then return end
    local query = path:match("^w/index%.php%?search=([^&]+)")
    if query then return wikiSearch(lang, query) end
    local name = path:match("^wiki/([^?]+)")
    -- Lists, files and help pages are fine as they are.
    if name and not name:match("^%a+:%S") then return wikiArticle(lang, name, path:match("[?&]section=(%d+)")) end
end

-- One call for the browser: returns {html, title, address}, {book, size, address} or {error}.
function Page.load(address)
    -- DuckDuckGo wraps its results in a redirect.
    local wrapped = address:match("duckduckgo%.com/l/%?.-uddg=([^&]+)")
    if wrapped then address = decode(wrapped) end
    local result = github(address) or wikipedia(address)
    if not result then
        result = Page.fetch(address)
        if result.body then
            if result.mime == "text/plain" or result.mime == "application/json" then
                result.html = "<pre>" .. Page.escape(result.body:sub(1, MAX_SHOWN)) .. "</pre>"
                result.title = result.address
            elseif result.mime:find("html") or result.mime:find("xml") then
                result.html, result.title = Page.simplify(result.body, result.address)
            else
                return { error = "The Kindle cannot open that kind of file" }
            end
            result.body = nil
        end
    end
    result.address = result.address or address
    return result
end

return Page
