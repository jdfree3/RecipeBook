-- Recipe Book for the Xteink X4 Pro (XTOS Licorice, API 2.x, 480 x 800; uses tools/gamekit).
--
-- Reads the public repo jdfree3/recipebook: index.json lists the recipe types and their recipes,
-- recipes/<type>/<id>.json holds each recipe in the standard format (see the repo's README). The
-- index and every recipe are cached with ctx.storage, and all recipes are fetched in the background
-- after the index, so the book reads offline in the kitchen. A recipe file is cached under its
-- revision (the index's `rev`), so an edited recipe is fetched again and the old copy dropped.
--
-- Screens: home (types with counts), a type's list of recipes, and the recipe in pages
-- (ingredients, then method, then notes). Side buttons and swipes turn pages; Back goes up a level.

local W, H = kit.W, kit.H
local MX = 20
local BASE = 'https://raw.githubusercontent.com/jdfree3/recipebook/main/'
local UA = 'RecipeBook/0.1'
local LH = { small = 24, medium = 30, large = 36 }      -- line steps: font height plus leading
local BTN_Y, BTN_H = 728, 60
local PAGE_TOP, PAGE_BOTTOM = 52, 712
local ROW_H = 86
local FULL_EVERY = 6
local MONTHS = { 'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec' }

local S = {
  screen = 'home',      -- 'home', 'list', 'recipe'
  index = nil,          -- decoded index.json
  cat = nil,            -- the type shown (an index category)
  lpage = 1,            -- page of the recipe list
  entry = nil,          -- index entry of the recipe shown
  rec = nil,            -- the recipe, decoded
  L = nil,              -- its layout { pages, ing_page, method_page }
  pg = 1,
  status = nil,
  pf = nil,             -- offline download progress { done, total }
  turns = 0,
  want = nil,           -- id of the recipe being waited for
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

------------------------------------------------------------------ recipe layout

-- a recipe -> pages of draw items { kind, y, ... }
local function layout(r, entry)
  local items = {}       -- { kind, text, font, h, keep }  in reading order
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
  if r.description and r.description ~= '' then
    add('gap', nil, nil, 10)
    for _k, l in ipairs(wrap(r.description, 'medium', TW)) do add('text', l, 'medium', LH.medium) end
  end

  local function section(title, groups, numbered, name)
    add('gap', nil, nil, 18)
    local head = add('head', title, 'large', LH.large + 8, { keep = 2 })
    local n = 0
    for _g, grp in ipairs(groups or {}) do
      if grp.name and grp.name ~= '' then
        add('gap', nil, nil, 6)
        for _k, l in ipairs(wrap(grp.name, 'medium', TW)) do add('sub', l, 'medium', LH.medium, { keep = 1 }) end
      end
      for _i, s in ipairs(grp.items or {}) do
        n = n + 1
        local lead = numbered and (n .. '.') or nil
        local indent = numbered and 38 or 20
        local lines = wrap(s, name, TW - indent)
        for k, l in ipairs(lines) do
          add('item', l, name, LH[name], { lead = (k == 1) and (lead or '') or nil, bullet = (k == 1) and not numbered, indent = indent })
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
    add('gap', nil, nil, 14)
    add('text', fit('Source: ' .. host_of(r.source.url), 'small', TW), 'small', LH.small)
  end

  -- paginate: a heading never ends a page alone
  local pages, page, y = {}, {}, PAGE_TOP
  local where = {}
  local i = 1
  while i <= #items do
    local it = items[i]
    local need = it.h
    if it.keep then
      local j, extra = i + 1, 0
      for _k = 1, it.keep do
        while items[j] and items[j].kind == 'gap' do extra = extra + items[j].h; j = j + 1 end
        if items[j] then extra = extra + items[j].h; j = j + 1 end
      end
      need = need + extra
    end
    if y + need > PAGE_BOTTOM and #page > 0 then
      pages[#pages + 1] = page; page = {}; y = PAGE_TOP
    end
    if not (it.kind == 'gap' and #page == 0) then
      if it.kind ~= 'gap' then page[#page + 1] = { it = it, y = y } end
      y = y + it.h
    end
    where[it] = #pages + 1
    i = i + 1
  end
  if #page > 0 then pages[#pages + 1] = page end
  return { pages = pages, ing_page = where[ing] or 1, method_page = where[met] or 1 }
end

------------------------------------------------------------------ data flow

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
      if S.want == e.id and body then
        local r = decode(body)
        if r then S.rec, S.L, S.pg, S.want, S.status = r, layout(r, e), 1, nil, nil; refresh(true) end
      end
    end, false)
  end
end

local function find_cat(id)
  for _k, c in ipairs((S.index and S.index.categories) or {}) do if c.id == id then return c end end
  return nil
end

local function fetch_index()
  S.status = 'Checking for new recipes...'
  get(BASE .. 'index.json?t=' .. now_ms(), function(body, err)
    local t = body and decode(body) or nil
    if t and type(t.categories) == 'table' then
      S.index = t
      swrite('index.json', body)
      S.status = nil
      if S.cat then S.cat = find_cat(S.cat.id) or S.cat end
      clean_cache()
      prefetch()
    elseif S.index then S.status = 'Offline: showing the saved book'
    else S.status = 'Could not load recipes (' .. tostring(err or 'bad data') .. '). Tap Refresh.' end
  end, true)
end

local function open_recipe(e)
  S.screen, S.entry, S.rec, S.L, S.pg = 'recipe', e, nil, nil, 1
  local cached = sread(f_rec(e))
  local r = cached and decode(cached) or nil
  if r then S.rec, S.L = r, layout(r, e); refresh(true); return end
  S.want, S.status = e.id, 'Loading recipe...'
  get(BASE .. e.path .. '?r=' .. tostring(e.rev or ''), function(body, err)
    if S.want ~= e.id then return end
    local x = body and decode(body) or nil
    if x then
      swrite(f_rec(e), body)
      S.rec, S.L, S.want, S.status = x, layout(x, e), nil, nil
    else S.status = 'Could not load this recipe (' .. tostring(err or 'bad data') .. ').' end
    refresh(true)
  end, true)
  refresh(true)
end

------------------------------------------------------------------ drawing

local function cats_with_recipes()
  local out = {}
  for _k, c in ipairs((S.index and S.index.categories) or {}) do
    if c.recipes and #c.recipes > 0 then out[#out + 1] = c end
  end
  return out
end
local HOME_Y, HOME_ROW = 98, 64
local REFRESH = { x = W - 16 - 116, y = 16, w = 116, h = 44 }

local function draw_home(gg)
  text(gg, 16, 20, 'Recipe Book', 'large')
  kit.button(gg, REFRESH.x, REFRESH.y, REFRESH.w, REFRESH.h, 'Refresh', { font = 'small' })
  local sub
  if S.status then sub = S.status
  elseif S.pf then sub = 'Saving for offline: ' .. S.pf.done .. ' of ' .. S.pf.total
  elseif S.index then
    local n = S.index.count or #all_entries()
    sub = n .. (n == 1 and ' recipe' or ' recipes') .. (pretty_date(S.index.updated) and (', updated ' .. pretty_date(S.index.updated)) or '')
  else sub = 'Loading...' end
  text(gg, 16, 62, fit(sub, 'small', W - 32), 'small')
  gg:line(16, 88, W - 16, 88, { line_width = 2 })
  local cs = cats_with_recipes()
  if S.index and #cs == 0 then
    local y = HOME_Y + 10
    for _k, l in ipairs(wrap('No recipes yet. Add one with the recipe-book skill, then tap Refresh.', 'medium', W - 40)) do
      text(gg, MX, y, l, 'medium'); y = y + LH.medium
    end
  end
  for k, c in ipairs(cs) do
    local y = HOME_Y + (k - 1) * (HOME_ROW + 6)
    if y + HOME_ROW > H - 8 then break end
    gg:rect(16, y, W - 32, HOME_ROW, { line_width = 2 })
    text(gg, 32, y + (HOME_ROW - 24) // 2, c.name, 'medium')
    text_right(gg, W - 32, y + (HOME_ROW - 20) // 2, tostring(#c.recipes), 'small')
  end
end

local function list_pages()
  local per = (H - 8 - 80) // ROW_H
  local n = #((S.cat and S.cat.recipes) or {})
  return math.max(1, (n + per - 1) // per), per
end
local BACK = { x = 16, y = 12, w = 96, h = 44 }

local function draw_list(gg)
  kit.button(gg, BACK.x, BACK.y, BACK.w, BACK.h, 'Back')
  text(gg, 128, 16, fit(S.cat.name, 'large', W - 128 - 110), 'large')
  local np, per = list_pages()
  text_right(gg, W - 16, 26, np > 1 and (S.lpage .. ' of ' .. np) or (#S.cat.recipes .. (#S.cat.recipes == 1 and ' recipe' or ' recipes')), 'small')
  gg:line(16, 66, W - 16, 66, { line_width = 2 })
  local first = (S.lpage - 1) * per
  for k = 1, per do
    local e = S.cat.recipes[first + k]
    if not e then break end
    local y = 76 + (k - 1) * ROW_H
    text(gg, MX, y + 10, fit(e.title, 'medium', W - 2 * MX), 'medium')
    local meta = {}
    if minutes(e.minutes) then meta[#meta + 1] = minutes(e.minutes) end
    if e.yield and e.yield ~= '' then meta[#meta + 1] = e.yield end
    if #meta > 0 then text(gg, MX, y + 46, fit(table.concat(meta, '  |  '), 'small', W - 2 * MX), 'small') end
    gg:line(16, y + ROW_H - 4, W - 16, y + ROW_H - 4, { line_width = 1 })
  end
end

local function recipe_buttons()
  return { 'Back', 'Ingredients', 'Method' }
end
local function button_rect(k, n)
  local bw = (W - 32 - (n - 1) * 10) // n
  return 16 + (k - 1) * (bw + 10), BTN_Y, bw, BTN_H
end

local function draw_recipe(gg)
  local np = S.L and #S.L.pages or 1
  local head = S.entry and S.entry.title or 'Recipe'
  if S.L and S.pg == 1 then head = (S.cat and S.cat.name) or '' end
  text(gg, 16, 12, fit(head, 'small', W - 140), 'small')
  if S.L then text_right(gg, W - 16, 12, S.pg .. ' of ' .. np, 'small') end
  gg:line(16, 40, W - 16, 40, { line_width = 2 })
  if not S.L then
    local y = PAGE_TOP + 20
    for _k, l in ipairs(wrap(S.status or 'Loading recipe...', 'medium', W - 40)) do text(gg, MX, y, l, 'medium'); y = y + LH.medium end
  else
    for _k, p in ipairs(S.L.pages[S.pg] or {}) do
      local it, y = p.it, p.y
      if it.kind == 'head' then
        text(gg, MX, y + 4, it.text, 'large')
        gg:line(MX, y + LH.large + 4, W - MX, y + LH.large + 4, { line_width = 1 })
      elseif it.kind == 'item' then
        if it.bullet then gg:rect(MX + 2, y + 10, 7, 7, { fill = true }) end
        if it.lead and it.lead ~= '' then text(gg, MX, y, it.lead, it.font) end
        text(gg, MX + it.indent, y, it.text, it.font)
      else
        text(gg, MX, y, it.text, it.font)
      end
    end
  end
  local bs = recipe_buttons()
  for k, b in ipairs(bs) do
    local x, y, bw, bh = button_rect(k, #bs)
    kit.button(gg, x, y, bw, bh, b, { line_width = k == 1 and 3 or 2 })
  end
end

function on_draw(_c, gg)
  if not gg then return end
  local ok, e = pcall(function()
    gg:clear(0)
    if S.screen == 'recipe' then draw_recipe(gg)
    elseif S.screen == 'list' and S.cat then draw_list(gg)
    else draw_home(gg) end
    if ERR then text(gg, 12, H - 24, kit.short('ERR ' .. ERR, 46), 'small') end
  end)
  if not ok then pcall(function() gg:text(8, H - 60, kit.short('draw ERR ' .. tostring(e), 46)) end) end
end

------------------------------------------------------------------ input

local function in_rect(x, y, r) return x >= r.x and x < r.x + r.w and y >= r.y and y < r.y + r.h end

local function go_back()
  if S.screen == 'recipe' then S.screen, S.want, S.status = (S.cat and 'list' or 'home'), nil, nil; refresh(true); return true end
  if S.screen == 'list' then S.screen = 'home'; refresh(true); return true end
  return false
end

local function turn(d)
  if S.screen == 'recipe' and S.L then
    local p = math.max(1, math.min(#S.L.pages, S.pg + d))
    if p ~= S.pg then S.pg = p; turned() end
  elseif S.screen == 'list' then
    local np = list_pages()
    local p = math.max(1, math.min(np, S.lpage + d))
    if p ~= S.lpage then S.lpage = p; turned() end
  end
end

local function tap(x, y)
  if S.screen == 'home' then
    if in_rect(x, y, REFRESH) then fetch_index(); return end
    for k, c in ipairs(cats_with_recipes()) do
      local ry = HOME_Y + (k - 1) * (HOME_ROW + 6)
      if y >= ry and y < ry + HOME_ROW and x >= 16 and x < W - 16 then
        S.cat, S.lpage, S.screen = c, 1, 'list'; refresh(true); return
      end
    end
  elseif S.screen == 'list' then
    if in_rect(x, y, BACK) then go_back(); return end
    local _np, per = list_pages()
    if y >= 76 then
      local k = (y - 76) // ROW_H + 1
      local e = k <= per and S.cat.recipes[(S.lpage - 1) * per + k] or nil
      if e then open_recipe(e) end
    end
  elseif S.screen == 'recipe' then
    local bs = recipe_buttons()
    for k, b in ipairs(bs) do
      local bx, by, bw, bh = button_rect(k, #bs)
      if x >= bx and x < bx + bw and y >= by and y < by + bh then
        if b == 'Back' then go_back()
        elseif S.L and b == 'Ingredients' then if S.pg ~= S.L.ing_page then S.pg = S.L.ing_page; turned() end
        elseif S.L and b == 'Method' then if S.pg ~= S.L.method_page then S.pg = S.L.method_page; turned() end end
        return
      end
    end
    if y > 40 and y < BTN_Y then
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
  local ok, e = pcall(function()
    local cached = sread('index.json')
    local t = cached and decode(cached) or nil
    if t and type(t.categories) == 'table' then S.index = t end
    fetch_index()
  end)
  if not ok then ERR = tostring(e) end
end
function on_leave() pcall(function() ctx.net:keep_wifi(1) end) end

if rawget(_G, '__TEST') then
  __TEST.api = { S = function() return S end, layout = layout, open_recipe = open_recipe, fetch_index = fetch_index,
                 button_rect = button_rect, net = function() return net end }
end
