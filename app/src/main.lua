-- Recipe Book for the Xteink X4 Pro (XTOS Licorice, API 2.x, 480 x 800; uses tools/gamekit).
--
-- Reads the public repo jdfree3/recipebook: index.json lists the recipe types and their recipes,
-- recipes/<type>/<id>.json holds each recipe in the standard format (see the repo's README). The
-- index, every recipe and the art (app/art/*.jpg) are cached with ctx.storage and fetched in the
-- background, so the book reads offline in the kitchen. A recipe file is cached under its
-- revision (the index's `rev`), so an edited recipe is fetched again and the old copy dropped.
--
-- Look: a cottage kitchen drawing across the top of home, the recipe types as notebook pages
-- (filled types first, sheets stacked behind them; empty ones dotted, "None yet!"), a menu with
-- top rated, recently added, sorting, refresh and offline status, and star ratings out of 5
-- kept on this device (ratings.txt): tap a star to rate, tap it again to clear. Each recipe also has
-- personal notes (one short line each, typed on the device, kept in n_<id>.txt), and each type's list
-- has its own sort button (sorts.txt), falling back to the sort chosen in the menu. Up to 3 recipes
-- stay open as tabs along the top of the recipe screen; Back is always the same pill at the top left.
--
-- The art is plain black and white JPEGs drawn at their own size (the host does not scale on
-- decode); page tiles, icons and the dotted rule are pictures too, so a screen stays well under
-- the host's ~1024 drawing commands. Without a picture the app draws a plain frame instead.

local W, H = kit.W, kit.H
local MX = 20
local BASE = 'https://raw.githubusercontent.com/jdfree3/recipebook/main/'
local UA = 'RecipeBook/0.4'
local LH = { small = 24, medium = 30, large = 36 }      -- line steps: font height plus leading
local BTN_Y, BTN_H = 726, 60
local PAGE_TOP, PAGE_BOTTOM = 78, 712
local FULL_EVERY = 6
local MONTHS = { 'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec' }
local ART = {   -- name -> width, height (the JPEG's own size)
  banner = { 480, 270 }, herbs = { 96, 162 }, basket = { 190, 136 }, loaf = { 240, 140 },
  page1 = { 218, 84 }, page2 = { 218, 84 }, blank = { 218, 84 }, dots = { 448, 4 },
  icon_breakfast = { 40, 40 }, icon_mains = { 40, 40 }, icon_soups = { 40, 40 }, icon_salads = { 40, 40 },
  icon_sides = { 40, 40 }, icon_breads = { 40, 40 }, icon_desserts = { 40, 40 }, icon_snacks = { 40, 40 },
  icon_drinks = { 40, 40 }, icon_sauces = { 40, 40 }, icon_star = { 40, 40 }, icon_clock = { 40, 40 },
  icon_sort = { 40, 40 }, icon_refresh = { 40, 40 }, icon_offline = { 40, 40 },
}
local ART_V = 1          -- bump when the pictures in app/art change, so devices fetch them again

local S = {
  screen = 'home',      -- 'home', 'menu', 'list', 'recipe'
  index = nil,          -- decoded index.json
  list = nil,           -- the list shown: { id, name, icon, recipes }
  lpage = 1,            -- page of the list (or of the home grid)
  hpage = 1,
  entry = nil,          -- index entry of the recipe shown
  rec = nil,            -- the recipe, decoded
  L = nil,              -- its layout { pages, ing_page, method_page }
  pg = 1,
  status = nil,
  pf = nil,             -- offline download progress { done, total }
  turns = 0,
  want = nil,           -- id of the recipe being waited for
  ratings = {},         -- recipe id -> 1..5
  sort = 'rating',      -- default sort: 'az', 'rating', 'newest'
  sorts = {},           -- type id -> its own sort
  notes = {},           -- recipe id -> list of note lines (loaded when a recipe opens)
  tabs = {},            -- open recipes: { entry, rec, L, pg, status, used }; S.entry/rec/L/pg/rstatus mirror the active one
  rstatus = nil,        -- loading message of the active recipe
  useq = 0,
  checked = nil,        -- time of the last good index fetch, "8:12 pm"
  hits = {},            -- star tap targets drawn on this screen { x, y, w, h, id, n }
}
local ERR = nil

------------------------------------------------------------------ helpers

local function now_ms() return kit.now_ms() or 0 end
local function refresh(full) pcall(function() if full then ctx:invalidate('full') else ctx:invalidate() end end) end
local function turned()
  S.turns = S.turns + 1
  refresh(S.turns % FULL_EVERY == 0)
end
local function f(name) return kit.font(name) end
local function tw(name, s) return kit.width(f(name), s) end
local function text(gg, x, y, s, name) gg:text(x, y, s, { font = f(name) }) end
local function text_right(gg, x, y, s, name) gg:text(x - tw(name, s), y, s, { font = f(name) }) end
local function trim(s) return (tostring(s or ''):gsub('^%s+', ''):gsub('%s+$', '')) end

-- word wrap on spaces; a word wider than the line is cut
local function wrap(s, name, maxw)
  local out = {}
  for para in (tostring(s) .. '\n'):gmatch('([^\n]*)\n') do
    local line = ''
    for word in para:gmatch('[^ \t]+') do
      local w = word
      while tw(name, w) > maxw do
        local cut = #w
        while cut > 1 and tw(name, w:sub(1, cut)) > maxw do cut = cut - 1 end
        if line ~= '' then out[#out + 1] = line; line = '' end
        out[#out + 1] = w:sub(1, cut)
        w = w:sub(cut + 1)
      end
      if w ~= '' then
        local cand = line == '' and w or (line .. ' ' .. w)
        if line ~= '' and tw(name, cand) > maxw then out[#out + 1] = line; line = w else line = cand end
      end
    end
    out[#out + 1] = line
  end
  return out
end
local function fit(s, name, maxw)
  s = tostring(s)
  if tw(name, s) <= maxw then return s end
  while #s > 1 and tw(name, s .. '...') > maxw do s = s:sub(1, -2) end
  return trim(s) .. '...'
end

local function minutes(m)
  m = tonumber(m)
  if not m or m <= 0 then return nil end
  if m < 60 then return m .. ' min' end
  local h, r = m // 60, m % 60
  return h .. ' hr' .. (r > 0 and (' ' .. r .. ' min') or '')
end
local function pretty_date(d)
  local y, m, dd = tostring(d or ''):match('^(%d+)%-(%d+)%-(%d+)$')
  if not y or not MONTHS[tonumber(m)] then return nil end
  return MONTHS[tonumber(m)] .. ' ' .. tonumber(dd)
end
local function host_of(url) return (tostring(url or ''):match('^https?://([^/]+)') or ''):gsub('^www%.', '') end

------------------------------------------------------------------ JSON (small, strict enough)

local function json_decode(s)
  local pos = 1
  local ESC = { ['"'] = '"', ['\\'] = '\\', ['/'] = '/', b = '\b', f = '\f', n = '\n', r = '\r', t = '\t' }
  local function ws() pos = s:find('[^ \t\r\n]', pos) or (#s + 1) end
  local parse
  local function str()
    local buf, i = {}, pos + 1
    while true do
      local j = s:find('["\\]', i)
      if not j then error('unterminated string') end
      buf[#buf + 1] = s:sub(i, j - 1)
      if s:sub(j, j) == '"' then pos = j + 1; return table.concat(buf) end
      local e = s:sub(j + 1, j + 1)
      if ESC[e] then buf[#buf + 1] = ESC[e]; i = j + 2
      elseif e == 'u' then
        local cp = tonumber(s:sub(j + 2, j + 5), 16)
        buf[#buf + 1] = (cp and cp < 128) and string.char(cp) or '?'
        i = j + 6
      else error('bad escape') end
    end
  end
  function parse()
    ws()
    local c = s:sub(pos, pos)
    if c == '{' then
      local t = {}
      pos = pos + 1; ws()
      if s:sub(pos, pos) == '}' then pos = pos + 1; return t end
      while true do
        ws()
        if s:sub(pos, pos) ~= '"' then error('object key expected') end
        local k = str()
        ws()
        if s:sub(pos, pos) ~= ':' then error('colon expected') end
        pos = pos + 1
        t[k] = parse()
        ws()
        local d = s:sub(pos, pos)
        pos = pos + 1
        if d == '}' then return t end
        if d ~= ',' then error('comma expected') end
      end
    elseif c == '[' then
      local t = {}
      pos = pos + 1; ws()
      if s:sub(pos, pos) == ']' then pos = pos + 1; return t end
      while true do
        t[#t + 1] = parse()
        ws()
        local d = s:sub(pos, pos)
        pos = pos + 1
        if d == ']' then return t end
        if d ~= ',' then error('comma expected') end
      end
    elseif c == '"' then return str()
    elseif s:sub(pos, pos + 3) == 'true' then pos = pos + 4; return true
    elseif s:sub(pos, pos + 4) == 'false' then pos = pos + 5; return false
    elseif s:sub(pos, pos + 3) == 'null' then pos = pos + 4; return nil
    else
      local num = s:match('^-?%d+%.?%d*[eE]?[+-]?%d*', pos)
      if not num or num == '' then error('unexpected character at ' .. pos) end
      pos = pos + #num
      return tonumber(num)
    end
  end
  return parse()
end
local function decode(body)
  local ok, v = pcall(json_decode, body)
  if ok and type(v) == 'table' then return v end
  return nil
end

------------------------------------------------------------------ storage (the offline copy)

local function sread(name)
  local ok, s = pcall(function() return ctx.storage:read(name) end)
  return (ok and type(s) == 'string' and s ~= '') and s or nil
end
local function swrite(name, s) pcall(function() ctx.storage:write(name, s) end) end
local function safe(id) return (tostring(id):gsub('[^%w]', '_')) end
local function f_rec(e) return 'r_' .. safe(e.id) .. '_' .. safe(e.rev or '0') .. '.json' end

local function all_entries()
  local out = {}
  for _k, c in ipairs((S.index and S.index.categories) or {}) do
    for _j, e in ipairs(c.recipes or {}) do out[#out + 1] = e end
  end
  return out
end

-- drop cached recipes that are no longer in the index, or whose revision changed
local function clean_cache()
  local keep = {}
  for _k, e in ipairs(all_entries()) do keep[f_rec(e)] = true end
  local ok, names = pcall(function() return ctx.storage:list() end)
  if not ok or type(names) ~= 'table' then return end
  for _k, n in pairs(names) do
    local name = type(n) == 'table' and (n.name or n[1]) or n
    if type(name) == 'string' and name:match('^r_.*%.json$') and not keep[name] then
      pcall(function() ctx.storage:remove(name) end)
    end
  end
end

------------------------------------------------------------------ network (one request at a time)

local net = { queue = {}, inflight = nil }
local pump

pump = function()
  if net.inflight and net.inflight.since and now_ms() - net.inflight.since > net.inflight.timeout + 10000 then
    net.inflight = nil
  end
  if net.inflight or #net.queue == 0 then return end
  local job = table.remove(net.queue, 1)
  net.inflight, job.since = job, now_ms()
  pcall(function() ctx.net:keep_wifi(5 * 60 * 1000) end)
  local ok = pcall(function()
    ctx.net:request({ url = job.url, method = 'GET', headers = { ['User-Agent'] = UA }, timeout_ms = job.timeout },
      function(_c, resp)
        if net.inflight ~= job then return end
        net.inflight = nil
        local code = type(resp) == 'table' and (tonumber(resp.status) or tonumber(resp.code)) or nil
        local body = type(resp) == 'table' and resp.body or nil
        if type(body) == 'string' and (not code or code < 400) then pcall(job.done, body)
        else pcall(job.done, nil, code and ('HTTP ' .. code) or 'no answer') end
        pump()
        refresh()
      end)
  end)
  if not ok then
    net.inflight = nil
    pcall(job.done, nil, 'could not ask')
    pump()
  end
end

local function get(url, done, priority)
  local job = { url = url, done = done, timeout = 30000 }
  if priority then table.insert(net.queue, 1, job) else net.queue[#net.queue + 1] = job end
  pump()
end

------------------------------------------------------------------ settings and ratings (this device only)

local load_sorts
local function load_prefs()
  S.ratings = {}
  for id, v in (sread('ratings.txt') or ''):gmatch('([%w%-]+)=(%d)') do
    local n = tonumber(v)
    if n and n >= 1 and n <= 5 then S.ratings[id] = n end
  end
  load_sorts()
  local k = kit.kv(sread('prefs.txt'))
  if k.sort == 'az' or k.sort == 'rating' or k.sort == 'newest' then S.sort = k.sort end
  S.checked = k.checked ~= '' and k.checked or nil
end
function load_sorts()
  S.sorts = {}
  for id, v in (sread('sorts.txt') or ''):gmatch('([%w%-]+)=(%a+)') do
    if v == 'az' or v == 'rating' or v == 'newest' then S.sorts[id] = v end
  end
end
local function save_sorts()
  local t = {}
  for id, v in pairs(S.sorts) do t[#t + 1] = id .. '=' .. v end
  table.sort(t)
  swrite('sorts.txt', table.concat(t, '\n'))
end
local MAX_NOTES, NOTE_BYTES = 12, 256
local function f_notes(id) return 'n_' .. safe(id) .. '.txt' end
local function get_notes(id)
  if S.notes[id] then return S.notes[id] end
  local out = {}
  for raw in ((sread(f_notes(id)) or '') .. '\n'):gmatch('([^\n]*)\n') do
    local line = trim(raw)
    if line ~= '' then out[#out + 1] = line end
  end
  S.notes[id] = out
  return out
end
local function put_notes(id, list)
  S.notes[id] = list
  if #list == 0 then pcall(function() ctx.storage:remove(f_notes(id)) end)
  else swrite(f_notes(id), table.concat(list, '\n')) end
end
local function save_ratings()
  local t = {}
  for id, n in pairs(S.ratings) do t[#t + 1] = id .. '=' .. n end
  table.sort(t)
  swrite('ratings.txt', table.concat(t, '\n'))
end
local function save_prefs() swrite('prefs.txt', 'sort=' .. S.sort .. '\nchecked=' .. (S.checked or '')) end
local function rate(id, n)
  if S.ratings[id] == n then S.ratings[id] = nil else S.ratings[id] = n end
  save_ratings()
end

local function clock_label()
  local ok, t = pcall(function() return ctx.clock:now() end)
  if not ok or type(t) ~= 'table' or not t.hour then return nil end
  local h, m = tonumber(t.hour) or 0, tonumber(t.minute) or 0
  local ap = h >= 12 and 'pm' or 'am'
  h = h % 12; if h == 0 then h = 12 end
  return string.format('%d:%02d %s', h, m, ap)
end

------------------------------------------------------------------ art

local imgs = {}
local function f_art(name) return 'art' .. ART_V .. '_' .. name .. '.jpg' end
local function art(name)
  if imgs[name] then return imgs[name] end
  if imgs[name] == false then return nil end
  local bytes = sread(f_art(name))
  if not bytes or bytes:sub(1, 2) ~= '\255\216' then return nil end
  local ok, im = pcall(function() return ctx.image:decode(bytes) end)
  if ok and im then imgs[name] = im; return im end
  imgs[name] = false
  return nil
end
local function release_except(keep)
  for name, im in pairs(imgs) do
    if im and not keep[name] then pcall(function() im:release() end); imgs[name] = nil end
  end
end
local function draw_art(gg, name, x, y)
  local im = art(name)
  if not im then return false end
  local ok = pcall(function() gg:image(im, x, y) end)
  return ok
end
local function fetch_art()
  for name in pairs(ART) do
    if not sread(f_art(name)) then
      get(BASE .. 'app/art/' .. name .. '.jpg?v=' .. ART_V, function(body)
        if body and body:sub(1, 2) == '\255\216' then swrite(f_art(name), body); imgs[name] = nil end
      end, false)
    end
  end
end

------------------------------------------------------------------ shapes

-- a rounded rectangle as one polyline (or one filled polygon)
local function rr_points(x, y, w, h, r)
  local pts = {}
  local corners = { { x + w - r, y + r, -90 }, { x + w - r, y + h - r, 0 }, { x + r, y + h - r, 90 }, { x + r, y + r, 180 } }
  for _k, c in ipairs(corners) do
    for s = 0, 6 do
      local a = math.rad(c[3] + s * 15)
      pts[#pts + 1] = math.floor(c[1] + r * math.cos(a) + 0.5)
      pts[#pts + 1] = math.floor(c[2] + r * math.sin(a) + 0.5)
    end
  end
  pts[#pts + 1] = pts[1]; pts[#pts + 1] = pts[2]
  return pts
end
local function rrect(gg, x, y, w, h, r, lw, fill)
  local pts = rr_points(x, y, w, h, r)
  if fill then pcall(function() gg:polygon(pts, { fill = true, color = 0 }) end) end
  local ok = pcall(function() gg:polyline(pts, { line_width = lw or 2 }) end)
  if not ok then gg:rect(x, y, w, h, { line_width = lw or 2 }) end
end
local function double_box(gg, x, y, w, h, r)
  rrect(gg, x, y, w, h, r, 2, true)
  rrect(gg, x + 5, y + 5, w - 10, h - 10, math.max(2, r - 5), 2, false)
end
local function centered(gg, cx, y, s, name) text(gg, cx - tw(name, s) // 2, y, s, name) end
local function pill(gg, x, y, w, h, label, lw, name)
  name = name or 'medium'
  rrect(gg, x, y, w, h, h // 2, lw or 2, true)
  local s = fit(label, name, w - 16)
  text(gg, x + (w - tw(name, s)) // 2, y + (h - (name == 'small' and 20 or 24)) // 2 - 1, s, name)
end
local function star(gg, cx, cy, r, filled)
  local pts = {}
  for i = 0, 9 do
    local a = math.pi / 2 + i * math.pi / 5
    local rr = (i % 2 == 0) and r or r * 0.45
    pts[#pts + 1] = math.floor(cx + rr * math.cos(a) + 0.5)
    pts[#pts + 1] = math.floor(cy - rr * math.sin(a) + 0.5)
  end
  if filled then gg:polygon(pts, { fill = true })
  else
    pts[#pts + 1] = pts[1]; pts[#pts + 1] = pts[2]
    gg:polyline(pts, { line_width = r >= 14 and 3 or 2 })
  end
end
-- five stars; with an id they can be tapped (S.hits)
local function stars(gg, x, y, size, gap, n, id)
  for k = 1, 5 do
    local sx = x + (k - 1) * (size + gap)
    star(gg, sx + size // 2, y + size // 2 + size // 20, size // 2 - 1, k <= (n or 0))
    if id then S.hits[#S.hits + 1] = { x = sx - gap // 2, y = y - 8, w = size + gap, h = size + 16, id = id, n = k } end
  end
  return 5 * size + 4 * gap
end
local function dots(gg, x, y, w)
  if not draw_art(gg, 'dots', x, y) then gg:line(x, y + 2, x + (w or 448), y + 2, { line_width = 1 }) end
end
local function double_rule(gg, y)
  gg:line(16, y, W - 16, y, { line_width = 2 }); gg:line(16, y + 5, W - 16, y + 5, { line_width = 2 })
end

------------------------------------------------------------------ recipe layout

-- a recipe -> pages of draw items
local function layout(r, entry)
  local items = {}
  local function add(kind, s, name, h, extra)
    local it = { kind = kind, text = s, font = name, h = h }
    if extra then for k, v in pairs(extra) do it[k] = v end end
    items[#items + 1] = it
    return it
  end
  local TW = W - 2 * MX
  for _k, l in ipairs(wrap(r.title or entry.title or 'Recipe', 'large', TW)) do add('text', l, 'large', LH.large) end
  local meta = {}
  local t = r.time or {}
  local tot = minutes(t.total or ((t.prep or 0) + (t.cook or 0)))
  if tot then meta[#meta + 1] = tot end
  if r.yield and r.yield ~= '' then meta[#meta + 1] = r.yield elseif r.servings then meta[#meta + 1] = 'Serves ' .. r.servings end
  if #meta > 0 then for _k, l in ipairs(wrap(table.concat(meta, '  |  '), 'small', TW)) do add('text', l, 'small', LH.small) end end
  local src = r.source and (r.source.name or host_of(r.source.url)) or nil
  if src and src ~= '' then add('text', fit('From ' .. src, 'small', TW), 'small', LH.small) end
  add('rating', nil, nil, 80)
  if r.description and r.description ~= '' then
    for _k, l in ipairs(wrap(r.description, 'medium', TW)) do add('text', l, 'medium', LH.medium) end
  end

  do   -- my notes: typed on the device, one short line each
    local id = entry and entry.id
    local mine = id and get_notes(id) or {}
    add('gap', nil, nil, 10)
    add('head', 'My notes', 'large', LH.large + 14, { keep = 1 })
    for n, note in ipairs(mine) do
      for k, l in ipairs(wrap(note, 'medium', TW - 38)) do
        add('note', l, 'medium', LH.medium, { lead = k == 1 and (n .. '.') or nil, idx = n })
      end
      add('gap', nil, nil, 8)
    end
    if #mine == 0 then add('text', 'Nothing yet.', 'small', LH.small) end
    if #mine < MAX_NOTES then add('addnote', nil, nil, 54) end
  end

  local function section(title, groups, numbered, name)
    add('gap', nil, nil, 16)
    local head = add('head', title, 'large', LH.large + 14, { keep = 2 })
    local n = 0
    for _g, grp in ipairs(groups or {}) do
      if grp.name and grp.name ~= '' then
        add('gap', nil, nil, 6)
        for _k, l in ipairs(wrap(grp.name, 'medium', TW)) do add('sub', l, 'medium', LH.medium, { keep = 1 }) end
      end
      for _i, s in ipairs(grp.items or {}) do
        n = n + 1
        local indent = numbered and 38 or 20
        local lines = wrap(s, name, TW - indent)
        for k, l in ipairs(lines) do
          add('item', l, name, LH[name], { lead = (k == 1 and numbered) and (n .. '.') or nil, bullet = (k == 1) and not numbered, indent = indent })
        end
        add('gap', nil, nil, numbered and 8 or 2)
      end
    end
    return head
  end
  local ing = section('Ingredients', r.ingredients, false, 'medium')
  local met = section('Method', r.steps, true, 'medium')
  if r.notes and #r.notes > 0 then section('Notes', { { name = '', items = r.notes } }, false, 'small') end
  if r.source and r.source.url then
    add('gap', nil, nil, 10)
    add('text', fit('Source: ' .. host_of(r.source.url), 'small', TW), 'small', LH.small)
  end
  add('gap', nil, nil, 16)
  add('ratebox', nil, nil, 340)

  -- paginate: a heading never ends a page alone, and the rating box is never split
  local pages, page, y = {}, {}, PAGE_TOP
  local where = {}
  for i, item in ipairs(items) do
    local need = item.h
    if item.keep then
      local j, extra = i + 1, 0
      for _k = 1, item.keep do
        while items[j] and items[j].kind == 'gap' do extra = extra + items[j].h; j = j + 1 end
        if items[j] then extra = extra + items[j].h; j = j + 1 end
      end
      need = need + extra
    end
    if y + need > PAGE_BOTTOM and #page > 0 then
      pages[#pages + 1] = page; page = {}; y = PAGE_TOP
    end
    if not (item.kind == 'gap' and #page == 0) then
      if item.kind ~= 'gap' then page[#page + 1] = { it = item, y = y } end
      y = y + item.h
    end
    where[item] = #pages + 1
  end
  if #page > 0 then pages[#pages + 1] = page end
  return { pages = pages, ing_page = where[ing] or 1, method_page = where[met] or 1 }
end

------------------------------------------------------------------ data flow

local MAX_TABS = 3
local function find_tab(id)
  for i, t in ipairs(S.tabs) do if t.entry.id == id then return i, t end end
end
local function sync_active(t)
  if S.entry and S.entry.id == t.entry.id then S.rec, S.L, S.rstatus = t.rec, t.L, t.status end
end
local function save_tab()
  if not S.entry then return end
  local _i, t = find_tab(S.entry.id)
  if t then t.pg, t.rec, t.L, t.status = S.pg, S.rec, S.L, S.rstatus end
end
local function load_tab(t)
  S.entry, S.rec, S.L, S.pg, S.rstatus = t.entry, t.rec, t.L, t.pg or 1, t.status
end

local function prefetch()
  local missing = {}
  for _k, e in ipairs(all_entries()) do if not sread(f_rec(e)) then missing[#missing + 1] = e end end
  if #missing == 0 then S.pf = nil; return end
  S.pf = { done = 0, total = #missing }
  for _k, e in ipairs(missing) do
    get(BASE .. e.path .. '?r=' .. tostring(e.rev or ''), function(body)
      if S.pf then S.pf.done = S.pf.done + 1 end
      if body and decode(body) then swrite(f_rec(e), body) end
      if S.pf and S.pf.done >= S.pf.total then S.pf = nil end
      if body then
        local _i, t = find_tab(e.id)
        local r = t and not t.rec and decode(body) or nil
        if r then t.rec, t.L, t.status = r, layout(r, e), nil; sync_active(t); refresh(true) end
      end
    end, false)
  end
end

local function saved_count()
  local n, all = 0, all_entries()
  for _k, e in ipairs(all) do if sread(f_rec(e)) then n = n + 1 end end
  return n, #all
end

local refresh_list

local function fetch_index()
  S.status = 'Checking for new recipes...'
  get(BASE .. 'index.json?t=' .. now_ms(), function(body, err)
    local t = body and decode(body) or nil
    if t and type(t.categories) == 'table' then
      S.index = t
      swrite('index.json', body)
      S.status = nil
      S.checked = clock_label()
      save_prefs()
      if refresh_list then refresh_list() end
      clean_cache()
      prefetch()
    elseif S.index then S.status = 'Offline: showing the saved book'
    else S.status = 'Could not load recipes (' .. tostring(err or 'bad data') .. '). Tap Menu, then Refresh.' end
    fetch_art()
  end, true)
end

------------------------------------------------------------------ lists

local function sorted(rs, mode)
  mode = mode or S.sort
  local out = {}
  for _k, e in ipairs(rs or {}) do out[#out + 1] = e end
  local function by_title(a, b) return tostring(a.title):lower() < tostring(b.title):lower() end
  if mode == 'rating' then
    table.sort(out, function(a, b)
      local ra, rb = S.ratings[a.id] or 0, S.ratings[b.id] or 0
      if ra ~= rb then return ra > rb end
      return by_title(a, b)
    end)
  elseif mode == 'newest' then
    table.sort(out, function(a, b)
      local da, db = tostring(a.added or ''), tostring(b.added or '')
      if da ~= db then return da > db end
      return by_title(a, b)
    end)
  else table.sort(out, by_title) end
  return out
end

local SORT_LABEL = { az = 'A to Z', rating = 'Rating', newest = 'Newest' }
local SORT_NEXT = { az = 'rating', rating = 'newest', newest = 'az' }
local function sort_of(id) return S.sorts[id] or S.sort end
local function make_list(kind, c)
  if kind == 'cat' then
    return { kind = 'cat', id = c.id, name = c.name, icon = 'icon_' .. c.id, recipes = sorted(c.recipes, sort_of(c.id)), sortable = true }
  elseif kind == 'top' then
    local rs = {}
    for _k, e in ipairs(all_entries()) do if (S.ratings[e.id] or 0) >= 4 then rs[#rs + 1] = e end end
    rs = sorted(rs, 'rating')
    return { kind = 'top', name = 'Top rated', icon = 'icon_star', recipes = rs, note = '4 stars and up',
             empty = 'Nothing rated 4 stars or more yet. Rate a recipe on its first or last page.' }
  else
    local rs = sorted(all_entries(), 'newest')
    while #rs > 30 do table.remove(rs) end
    return { kind = 'recent', name = 'Recently added', icon = 'icon_clock', recipes = rs, note = 'Newest first' }
  end
end
refresh_list = function()
  if not S.list then return end
  if S.list.kind == 'cat' then
    for _k, c in ipairs((S.index and S.index.categories) or {}) do
      if c.id == S.list.id then S.list = make_list('cat', c); return end
    end
  else S.list = make_list(S.list.kind) end
end

-- the home grid: types with recipes first, then the empty ones, each group in categories.json order
local function home_cats()
  local full, empty = {}, {}
  for _k, c in ipairs((S.index and S.index.categories) or {}) do
    if c.recipes and #c.recipes > 0 then full[#full + 1] = c else empty[#empty + 1] = c end
  end
  for _k, c in ipairs(empty) do full[#full + 1] = c end
  return full
end

------------------------------------------------------------------ screens

local NEEDS = {
  home = { banner = true, page1 = true, page2 = true, blank = true },
  menu = { herbs = true, dots = true, icon_star = true, icon_clock = true, icon_sort = true, icon_refresh = true, icon_offline = true },
  list = { dots = true, basket = true },
  recipe = { dots = true, loaf = true },
}
local function go(screen)
  S.screen = screen
  local keep = {}
  for k in pairs(NEEDS[screen] or {}) do keep[k] = true end
  if screen == 'list' and S.list and S.list.icon then keep[S.list.icon] = true end
  if screen == 'recipe' then for _k, t in ipairs(S.tabs) do if t.cat then keep['icon_' .. t.cat] = true end end end
  release_except(keep)
  refresh(true)
end

local function fetch_recipe(t)
  local e = t.entry
  local cached = sread(f_rec(e))
  local r = cached and decode(cached) or nil
  if r then t.rec, t.L, t.status = r, layout(r, e), nil; sync_active(t); return end
  t.status, t.loading = 'Loading recipe...', true
  sync_active(t)
  get(BASE .. e.path .. '?r=' .. tostring(e.rev or ''), function(body, err)
    t.loading = false
    local x = body and decode(body) or nil
    if x then
      swrite(f_rec(e), body)
      if not t.rec then t.rec, t.L, t.status = x, layout(x, e), nil end
    elseif not t.rec then t.status = 'Could not load this recipe (' .. tostring(err or 'bad data') .. ').' end
    sync_active(t)
    refresh(true)
  end, true)
end

-- show a recipe: switches to its tab if it is already open, else opens a new tab
-- (the least recently used tab makes room when 3 are open)
local function cat_of(id)
  for _k, c in ipairs((S.index and S.index.categories) or {}) do
    for _j, e in ipairs(c.recipes or {}) do if e.id == id then return c.id end end
  end
end

local function open_recipe(e)
  save_tab()
  local _i, t = find_tab(e.id)
  if not t then
    if #S.tabs >= MAX_TABS then
      local oldest = 1
      for i, x in ipairs(S.tabs) do if (x.used or 0) < (S.tabs[oldest].used or 0) then oldest = i end end
      table.remove(S.tabs, oldest)
    end
    t = { entry = e, pg = 1, cat = cat_of(e.id) }
    S.tabs[#S.tabs + 1] = t
  end
  S.useq = S.useq + 1
  t.used = S.useq
  load_tab(t)
  go('recipe')
  if not t.rec and not t.loading then fetch_recipe(t) end
end

local function switch_tab(i)
  local t = S.tabs[i]
  if not t or (S.entry and S.entry.id == t.entry.id) then return end
  save_tab()
  S.useq = S.useq + 1
  t.used = S.useq
  load_tab(t)
  if not t.rec and not t.loading then fetch_recipe(t) end
  refresh(true)
end

------------------------------------------------------------------ drawing: home

local GRID_Y, TILE_W, TILE_H, TILE_GAP = 330, 218, 84, 6
local PER_HOME = 10
local MENU_BTN = { x = W - 16 - 100, y = 256, w = 100, h = 46 }
local function tile_xy(k) return 16 + ((k - 1) % 2) * (TILE_W + 12), GRID_Y + ((k - 1) // 2) * (TILE_H + TILE_GAP) end

local function home_sub()
  if S.status then return S.status end
  if S.pf then return 'Saving for offline: ' .. S.pf.done .. ' of ' .. S.pf.total end
  if S.index then
    local n = S.index.count or #all_entries()
    return n .. (n == 1 and ' recipe' or ' recipes') .. (pretty_date(S.index.updated) and (', updated ' .. pretty_date(S.index.updated)) or '')
  end
  return 'Loading...'
end

local function draw_home(gg)
  if not draw_art(gg, 'banner', 0, 0) then
    text(gg, MX, 120, 'Recipe Book', 'large')
    gg:line(16, 268, W - 16, 268, { line_width = 2 })
  end
  local sub = fit(home_sub(), 'small', 300)
  local lw = math.max(tw('large', 'Recipe Book'), tw('small', sub)) + 40
  double_box(gg, 16, 232, lw, 86, 14)
  text(gg, 36, 244, 'Recipe Book', 'large')
  text(gg, 36, 282, sub, 'small')
  pill(gg, MENU_BTN.x, MENU_BTN.y, MENU_BTN.w, MENU_BTN.h, 'Menu', 3)
  local cs = home_cats()
  local first = (S.hpage - 1) * PER_HOME
  for k = 1, PER_HOME do
    local c = cs[first + k]
    if not c then break end
    local x, y = tile_xy(k)
    local n = #(c.recipes or {})
    local pic = n == 0 and 'blank' or (n >= 3 and 'page2' or 'page1')
    if not draw_art(gg, pic, x, y) then gg:rect(x + 4, y + 2, TILE_W - 10, TILE_H - 6, { line_width = n == 0 and 1 or 2 }) end
    text(gg, x + 32, y + 12, fit(c.short or c.name, 'medium', TILE_W - 64), 'medium')
    text(gg, x + 32, y + 48, n == 0 and 'None yet!' or (n .. (n == 1 and ' recipe' or ' recipes')), 'small')
  end
  if #cs > PER_HOME then text_right(gg, W - 16, H - 26, S.hpage .. ' of ' .. ((#cs + PER_HOME - 1) // PER_HOME), 'small') end
  if S.index and #all_entries() == 0 and not S.status then
    text(gg, MX, H - 30, 'Add recipes with the recipe-book skill.', 'small')
  end
end

------------------------------------------------------------------ drawing: menu

local MENU_ROWS_Y = 186
local SORTS = { { 'az', 'A to Z' }, { 'rating', 'Rating' }, { 'newest', 'Newest' } }
local BACK = { x = 16, y = 10, w = 92, h = 46 }   -- the same Back pill on every screen
local function menu_rows()
  local n, all = saved_count()
  return {
    { key = 'top', icon = 'icon_star', label = 'Top rated', sub = '4 stars and up, every type', h = 74 },
    { key = 'recent', icon = 'icon_clock', label = 'Recently added', sub = 'Newest first', h = 74 },
    { key = 'sort', icon = 'icon_sort', label = 'Sort lists by (default)', h = 112 },
    { key = 'refresh', icon = 'icon_refresh', label = 'Refresh recipes', sub = S.status or (S.checked and ('Last checked ' .. S.checked) or 'Check GitHub for new recipes'), h = 74 },
    { key = 'saved', icon = 'icon_offline', label = 'Saved for offline', sub = (all > 0 and n == all) and ('All ' .. all .. (all == 1 and ' recipe' or ' recipes') .. ' saved') or (n .. ' of ' .. all .. ' saved'), h = 74 },
  }
end
local function sort_pill_rects(y)
  local out, x = {}, 80
  for _k, s in ipairs(SORTS) do
    local w = tw('small', s[2]) + 32
    out[#out + 1] = { x = x, y = y + 50, w = w, h = 44, key = s[1], label = s[2] }
    x = x + w + 8
  end
  return out
end

local function draw_menu(gg)
  draw_art(gg, 'herbs', W - 28 - 96, 0)
  pill(gg, BACK.x, BACK.y, BACK.w, BACK.h, 'Back', 3)
  text(gg, 18, 92, 'Menu', 'large')
  text(gg, 18, 130, 'What would you like?', 'small')
  double_rule(gg, 172)
  local y = MENU_ROWS_Y
  for _k, r in ipairs(menu_rows()) do
    draw_art(gg, r.icon, 24, y + (r.key == 'sort' and 12 or (r.h - 40) // 2))
    text(gg, 80, y + (r.key == 'sort' and 12 or 10), r.label, 'medium')
    if r.sub then text(gg, 80, y + 42, fit(r.sub, 'small', W - 100), 'small') end
    if r.key == 'sort' then
      for _j, p in ipairs(sort_pill_rects(y)) do pill(gg, p.x, p.y, p.w, p.h, p.label, p.key == S.sort and 4 or 2, 'small') end
    end
    y = y + r.h
    dots(gg, 16, y - 3)
  end
  text(gg, MX, H - 48, 'Ratings and notes stay on this device.', 'small')
end

------------------------------------------------------------------ drawing: lists

local LIST_Y, ROW_H = 118, 86
local function list_pages()
  local per = (H - 10 - LIST_Y) // ROW_H
  local n = #((S.list and S.list.recipes) or {})
  return math.max(1, (n + per - 1) // per), per
end

local function list_sort_rect()
  local w = tw('small', 'Sort: Newest') + 40
  return { x = W - 20 - w, y = 82, w = w, h = 32 }
end

local function draw_list(gg)
  local L = S.list
  pill(gg, BACK.x, BACK.y, BACK.w, BACK.h, 'Back', 3)
  local tx = 124
  if L.icon and draw_art(gg, L.icon, 122, 14) then tx = 176 end
  text(gg, tx, 17, fit(L.name, 'large', W - tx - 16), 'large')
  double_rule(gg, 72)
  local np, per = list_pages()
  local n = #L.recipes
  text(gg, 24, 88, n .. (n == 1 and ' recipe' or ' recipes') .. (np > 1 and ('  (' .. S.lpage .. ' of ' .. np .. ')') or ''), 'small')
  if L.sortable then
    local r = list_sort_rect()
    pill(gg, r.x, r.y, r.w, r.h, 'Sort: ' .. SORT_LABEL[sort_of(L.id)], 3, 'small')
  elseif L.note then text_right(gg, W - 24, 88, L.note, 'small') end
  local y = LIST_Y
  if n == 0 then
    for _k, l in ipairs(wrap(L.empty or 'No recipes here yet.', 'medium', W - 2 * MX)) do text(gg, MX, y + 10, l, 'medium'); y = y + LH.medium end
    y = y + 20
  end
  local first = (S.lpage - 1) * per
  for k = 1, per do
    local e = L.recipes[first + k]
    if not e then break end
    text(gg, 24, y + 12, fit(e.title, 'medium', W - 48), 'medium')
    local r = S.ratings[e.id]
    local x = 24
    if r then x = x + stars(gg, 24, y + 48, 20, 4, r) + 14
    else text(gg, 24, y + 46, 'Not rated yet', 'small'); x = x + tw('small', 'Not rated yet') + 14 end
    local meta = minutes(e.minutes) or ''
    if #get_notes(e.id) > 0 then meta = (meta ~= '' and (meta .. '  |  ') or '') .. 'Has notes' end
    if meta ~= '' then text(gg, x, y + 46, meta, 'small') end
    dots(gg, 16, y + ROW_H - 4)
    y = y + ROW_H
  end
  if y + 28 + 136 < H - 10 then draw_art(gg, 'basket', (W - 190) // 2, y + 28) end
end

------------------------------------------------------------------ drawing: recipe

local function recipe_buttons() return { 'Ingredients', 'Method' } end
-- top row: Back, Ingredients, Method and the page count. Tabs run along the bottom.
local BTN_W = { 152, 112, 72 }
local function button_rect(k, _n)
  local x = BACK.x + BACK.w + 8
  for i = 1, k - 1 do x = x + BTN_W[i] + 8 end
  return x, BACK.y, BTN_W[k], BACK.h
end
local TAB_GAP = 6
local function tab_rect(i)
  local n = math.max(2, math.min(MAX_TABS, #S.tabs))
  local w = (W - 32 - (n - 1) * TAB_GAP) // n
  return { x = 16 + (i - 1) * (w + TAB_GAP), y = BTN_Y, w = w, h = BTN_H }
end
local function close_rect(r) return { x = r.x + r.w - 40, y = r.y, w = 40, h = r.h } end

local function draw_recipe(gg)
  local np = S.L and #S.L.pages or 1
  pill(gg, BACK.x, BACK.y, BACK.w, BACK.h, 'Back', 3)
  double_rule(gg, 62)
  if not S.L then
    local y = PAGE_TOP + 20
    for _k, l in ipairs(wrap(S.rstatus or 'Loading recipe...', 'medium', W - 40)) do text(gg, MX, y, l, 'medium'); y = y + LH.medium end
  else
    local id = S.entry and S.entry.id
    local mine = id and S.ratings[id] or 0
    for _k, p in ipairs(S.L.pages[S.pg] or {}) do
      local it, y = p.it, p.y
      if it.kind == 'head' then
        text(gg, MX, y + 6, it.text, 'large')
        dots(gg, 16, y + LH.large + 6)
      elseif it.kind == 'item' then
        if it.bullet then gg:circle(MX + 4, y + 13, 4, { fill = true }) end
        if it.lead then text(gg, MX, y, it.lead, it.font) end
        text(gg, MX + it.indent, y, it.text, it.font)
      elseif it.kind == 'note' then
        if it.lead then text(gg, MX, y, it.lead, it.font) end
        text(gg, MX + 38, y, it.text, it.font)
        S.hits[#S.hits + 1] = { x = MX, y = y - 2, w = W - 2 * MX, h = it.h + 4, act = 'note', id = id, idx = it.idx }
      elseif it.kind == 'addnote' then
        pill(gg, MX, y + 4, 190, 46, 'Add a note', 3)
        S.hits[#S.hits + 1] = { x = MX, y = y + 4, w = 190, h = 46, act = 'note', id = id, idx = nil }
      elseif it.kind == 'rating' then
        double_box(gg, MX, y + 8, W - 2 * MX, 62, 14)
        text(gg, MX + 18, y + 28, 'Your rating', 'small')
        stars(gg, MX + 150, y + 22, 34, 8, mine, id)
      elseif it.kind == 'ratebox' then
        double_box(gg, 16, y, W - 32, 330, 24)
        if not draw_art(gg, 'loaf', (W - 240) // 2, y + 16) then centered(gg, W // 2, y + 70, '~', 'large') end
        centered(gg, W // 2, y + 168, 'How did it turn out?', 'medium')
        stars(gg, (W - 336) // 2, y + 208, 56, 14, mine, id)
        centered(gg, W // 2, y + 284, mine > 0 and ('You gave it ' .. mine .. (mine == 1 and ' star.' or ' stars.') .. ' Tap it again to clear.') or 'Tap a star to rate. Tap it again to clear.', 'small')
      else
        text(gg, MX, y, it.text, it.font)
      end
    end
  end
  for k, b in ipairs(recipe_buttons()) do
    local x, y, bw, bh = button_rect(k, 3)
    pill(gg, x, y, bw, bh, b, 2)
  end
  if S.L then
    local x, y, bw, bh = button_rect(3, 3)
    local s = S.pg .. ' of ' .. np
    text(gg, x + (bw - tw('small', s)) // 2, y + (bh - 20) // 2 - 1, s, 'small')
  end
  for i, t in ipairs(S.tabs) do
    local r = tab_rect(i)
    local active = S.entry and S.entry.id == t.entry.id
    rrect(gg, r.x, r.y, r.w, r.h, 18, active and 3 or 1, true)
    local tx = r.x + 14
    if t.cat and draw_art(gg, 'icon_' .. t.cat, r.x + 10, r.y + (r.h - 40) // 2) then tx = r.x + 58 end
    local room = r.x + r.w - tx - (active and 38 or 12)
    local title = t.entry.title or '?'
    if tw('small', title) > room then title = title:match('%S+') or title end
    text(gg, tx, r.y + (r.h - 20) // 2 - 1, fit(title, 'small', room), 'small')
    if active then
      local cx, cy = r.x + r.w - 24, r.y + r.h // 2
      gg:line(cx - 7, cy - 7, cx + 7, cy + 7, { line_width = 3 })
      gg:line(cx - 7, cy + 7, cx + 7, cy - 7, { line_width = 3 })
    end
  end
end

function on_draw(_c, gg)
  if not gg then return end
  S.hits = {}
  local ok, e = pcall(function()
    gg:clear(0)
    if S.screen == 'recipe' then draw_recipe(gg)
    elseif S.screen == 'list' and S.list then draw_list(gg)
    elseif S.screen == 'menu' then draw_menu(gg)
    else draw_home(gg) end
    if ERR then text(gg, 12, H - 24, kit.short('ERR ' .. ERR, 46), 'small') end
  end)
  if not ok then pcall(function() gg:text(8, H - 60, kit.short('draw ERR ' .. tostring(e), 46)) end) end
end

------------------------------------------------------------------ input

local function in_rect(x, y, r) return x >= r.x and x < r.x + r.w and y >= r.y and y < r.y + r.h end

local function open_list(L) S.list, S.lpage = L, 1; go('list') end

local function go_back()
  if S.screen == 'recipe' then save_tab(); refresh_list(); go(S.list and 'list' or 'home'); return true end
  if S.screen == 'list' then go(S.list and S.list.kind ~= 'cat' and 'menu' or 'home'); return true end
  if S.screen == 'menu' then go('home'); return true end
  return false
end

-- close the active tab: show a neighbouring tab, or go back to the list when it was the last
local function close_tab(i)
  local t = S.tabs[i]
  if not t then return end
  table.remove(S.tabs, i)
  if #S.tabs == 0 then S.entry, S.rec, S.L, S.rstatus = nil, nil, nil, nil; refresh_list(); go(S.list and 'list' or 'home'); return end
  local n = S.tabs[math.min(i, #S.tabs)]
  S.entry = nil
  S.useq = S.useq + 1
  n.used = S.useq
  load_tab(n)
  if not n.rec and not n.loading then fetch_recipe(n) end
  refresh(true)
end

local function turn(d)
  if S.screen == 'recipe' and S.L then
    local p = math.max(1, math.min(#S.L.pages, S.pg + d))
    if p ~= S.pg then S.pg = p; turned() end
  elseif S.screen == 'list' then
    local np = list_pages()
    local p = math.max(1, math.min(np, S.lpage + d))
    if p ~= S.lpage then S.lpage = p; turned() end
  elseif S.screen == 'home' then
    local np = math.max(1, (#home_cats() + PER_HOME - 1) // PER_HOME)
    local p = math.max(1, math.min(np, S.hpage + d))
    if p ~= S.hpage then S.hpage = p; turned() end
  end
end

-- add (idx nil) or edit a note with the on-screen keyboard; an empty result deletes the note
local function edit_note(id, idx)
  local list = {}
  for _k, n in ipairs(get_notes(id)) do list[#list + 1] = n end
  local start = idx and list[idx] or ''
  local entry, rec = S.entry, S.rec
  local ok = pcall(function()
    ctx.input:text({ title = idx and 'Edit note' or 'New note', text = start, max_bytes = NOTE_BYTES }, function(_c, v)
      local ok2, e = pcall(function()
        local t = trim(tostring(v or ''):gsub('[\r\n]+', ' '))
        if idx then
          if t == '' then table.remove(list, idx) else list[idx] = t end
        elseif t ~= '' and #list < MAX_NOTES then list[#list + 1] = t end
        put_notes(id, list)
        if S.entry == entry and rec then
          S.L = layout(rec, entry)
          if S.pg > #S.L.pages then S.pg = #S.L.pages end
        end
      end)
      if not ok2 then ERR = tostring(e) end
      refresh(true)
    end)
  end)
  if not ok then ERR = 'keyboard not available' end
end

local function tap(x, y)
  for _k, h in ipairs(S.hits) do
    if in_rect(x, y, h) then
      if h.act == 'note' then edit_note(h.id, h.idx) else rate(h.id, h.n); refresh() end
      return
    end
  end
  if S.screen == 'home' then
    if in_rect(x, y, MENU_BTN) then go('menu'); return end
    local cs = home_cats()
    for k = 1, PER_HOME do
      local c = cs[(S.hpage - 1) * PER_HOME + k]
      if not c then break end
      local tx, ty = tile_xy(k)
      if in_rect(x, y, { x = tx, y = ty, w = TILE_W, h = TILE_H }) then open_list(make_list('cat', c)); return end
    end
  elseif S.screen == 'menu' then
    if in_rect(x, y, BACK) then go_back(); return end
    local ry = MENU_ROWS_Y
    for _k, r in ipairs(menu_rows()) do
      if y >= ry and y < ry + r.h then
        if r.key == 'top' then open_list(make_list('top'))
        elseif r.key == 'recent' then open_list(make_list('recent'))
        elseif r.key == 'refresh' then fetch_index()
        elseif r.key == 'saved' then prefetch(); fetch_art()
        elseif r.key == 'sort' then
          for _j, p in ipairs(sort_pill_rects(ry)) do
            if in_rect(x, y, p) then S.sort = p.key; save_prefs(); refresh_list() end
          end
        end
        return
      end
      ry = ry + r.h
    end
  elseif S.screen == 'list' then
    if in_rect(x, y, BACK) then go_back(); return end
    local _np, per = list_pages()
    if S.list.sortable and in_rect(x, y, list_sort_rect()) then
      S.sorts[S.list.id] = SORT_NEXT[sort_of(S.list.id)] or 'az'
      save_sorts(); S.lpage = 1; refresh_list(); refresh(true)
      return
    end
    if y >= LIST_Y then
      local k = (y - LIST_Y) // ROW_H + 1
      local e = k <= per and S.list.recipes[(S.lpage - 1) * per + k] or nil
      if e then open_recipe(e) end
    end
  elseif S.screen == 'recipe' then
    if in_rect(x, y, BACK) then go_back(); return end
    for i, t in ipairs(S.tabs) do
      local r = tab_rect(i)
      if in_rect(x, y, r) then
        if S.entry and S.entry.id == t.entry.id then
          if in_rect(x, y, close_rect(r)) then close_tab(i) end
        else switch_tab(i) end
        return
      end
    end
    for k, b in ipairs(recipe_buttons()) do
      local bx, by, bw, bh = button_rect(k, 3)
      if x >= bx and x < bx + bw and y >= by and y < by + bh then
        if S.L and b == 'Ingredients' then if S.pg ~= S.L.ing_page then S.pg = S.L.ing_page; turned() end
        elseif S.L and b == 'Method' then if S.pg ~= S.L.method_page then S.pg = S.L.method_page; turned() end end
        return
      end
    end
    if y > 72 and y < BTN_Y - 4 then
      if x > W * 2 // 3 then turn(1) elseif x < W // 3 then turn(-1) end
    end
  end
end

function on_input(_c, ev)
  ERR = nil
  local handled = true
  local ok, e = pcall(function()
    if type(ev) ~= 'table' then return end
    if ev.type == 'pointer' and ev.phase == 'up' then
      local gs = ev.gesture
      if gs == 'swipe_left' or gs == 'swipe_up' then turn(1)
      elseif gs == 'swipe_right' or gs == 'swipe_down' then turn(-1)
      else tap(ev.x or 0, ev.y or 0) end
    elseif ev.type == 'key' and ev.key == 'back' then
      if ev.phase ~= 'up' and ev.phase ~= nil then return end
      handled = go_back()
    elseif ev.type == 'key' and kit.key_accepted(ev) then
      if ev.key == 'down' or ev.key == 'right' then turn(1)
      elseif ev.key == 'up' or ev.key == 'left' then turn(-1) end
    end
  end)
  if not ok then ERR = tostring(e) end
  refresh()
  return handled
end

function on_load(_c)
  local ok, e = pcall(load_prefs)
  if not ok then ERR = tostring(e) end
  ok, e = pcall(function()
    local cached = sread('index.json')
    local t = cached and decode(cached) or nil
    if t and type(t.categories) == 'table' then S.index = t end
  end)
  if not ok then ERR = tostring(e) end
  ok, e = pcall(fetch_index)   -- always runs, even if reading the saved prefs or book failed
  if not ok then ERR = tostring(e) end
end
function on_leave() pcall(function() ctx.net:keep_wifi(1) end) end

if rawget(_G, '__TEST') then
  __TEST.api = { S = function() return S end, layout = layout, open_recipe = open_recipe, fetch_index = fetch_index,
                 button_rect = button_rect, net = function() return net end, tile_xy = tile_xy, menu_rows = menu_rows,
                 sort_pill_rects = sort_pill_rects, MENU_BTN = MENU_BTN, list_sort_rect = list_sort_rect, get_notes = get_notes }
end
