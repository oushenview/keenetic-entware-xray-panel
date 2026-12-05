-- http.lua — CGI: разбор запроса, защита (Host, CSRF, размер тела), ответы.

local json = require("json")
local L = require("i18n").L

local M = {}

M.MAX_BODY = 65536

M.STATUS_TEXT = {
  [200] = "OK", [400] = "Bad Request", [403] = "Forbidden", [404] = "Not Found",
  [405] = "Method Not Allowed", [409] = "Conflict", [413] = "Payload Too Large",
  [422] = "Unprocessable Entity", [500] = "Internal Server Error",
  [503] = "Service Unavailable",
}

local function url_decode(s)
  s = s:gsub("%+", " ")
  return (s:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end))
end

function M.parse_query(qs)
  local q = {}
  for pair in (qs or ""):gmatch("[^&]+") do
    local k, v = pair:match("^([^=]*)=?(.*)$")
    if k and k ~= "" then q[url_decode(k)] = url_decode(v) end
  end
  return q
end

--- Собрать описание запроса. getenv можно подменить в тестах.
function M.request(getenv)
  getenv = getenv or os.getenv
  local path = getenv("PATH_INFO") or "/"
  if path == "" then path = "/" end
  path = path:gsub("/+$", "")
  if path == "" then path = "/" end
  return {
    method = (getenv("REQUEST_METHOD") or "GET"):upper(),
    path = path,
    query = M.parse_query(getenv("QUERY_STRING")),
    content_type = getenv("CONTENT_TYPE") or "",
    content_length = tonumber(getenv("CONTENT_LENGTH") or "0"),
    x_requested_with = getenv("HTTP_X_REQUESTED_WITH"),
    host = getenv("HTTP_HOST"),
    origin = getenv("HTTP_ORIGIN"),
    sec_fetch_site = getenv("HTTP_SEC_FETCH_SITE"),
  }
end

--- Список допустимых значений заголовка Host.
function M.allowed_hosts(conf)
  local port = tostring(conf.PANEL_PORT or "")
  local list = {}
  local function add(h)
    h = h:lower()
    list[#list + 1] = h .. ":" .. port
    if port == "80" then list[#list + 1] = h end
  end
  add(conf.PANEL_HOST or "")
  for h in tostring(conf.PANEL_EXTRA_HOSTS or ""):gmatch("%S+") do add(h) end
  return list
end

--- Защита от DNS-rebinding: Host обязан совпадать с адресом панели.
function M.check_host(req, allowed)
  local host = (req.host or ""):lower()
  if host == "" then return false end
  for _, h in ipairs(allowed) do
    if host == h then return true end
  end
  return false
end

--- CSRF: POST только с X-Requested-With: xray-panel и application/json;
--- если браузер прислал Origin / Sec-Fetch-Site — они должны быть своими.
function M.check_csrf(req, allowed)
  if req.x_requested_with ~= "xray-panel" then return false, L("нет заголовка X-Requested-With", "the X-Requested-With header is missing") end
  local ct = req.content_type:lower()
  if not (ct == "application/json" or ct:match("^application/json%s*;")) then
    return false, L("Content-Type должен быть application/json", "Content-Type must be application/json")
  end
  local sfs = req.sec_fetch_site
  if sfs and sfs ~= "" and sfs ~= "same-origin" and sfs ~= "none" then
    return false, L("запрос с чужого сайта", "request from another site")
  end
  local origin = req.origin
  if origin and origin ~= "" and origin ~= "null" then
    local o = origin:lower():match("^https?://([^/]+)$")
    local ok = false
    if o then
      for _, h in ipairs(allowed) do
        if o == h then ok = true break end
      end
    end
    if not ok then return false, L("запрос с чужого сайта", "request from another site") end
  end
  return true
end

--- Прочитать тело запроса (не больше MAX_BODY байт).
--- Возвращает строку или nil, http-статус, сообщение.
function M.read_body(req, stdin)
  local n = req.content_length
  if n == nil or n < 0 then return nil, 400, L("Некорректный Content-Length", "Invalid Content-Length") end
  if n > M.MAX_BODY then return nil, 413, L("Слишком большой запрос (максимум 64 КБ)", "The request is too large (64 KB at most)") end
  if n == 0 then return "" end
  stdin = stdin or io.stdin
  local body = stdin:read(n) or ""
  if #body ~= n then return nil, 400, L("Тело запроса получено не полностью", "The request body was not received in full") end
  return body
end

--- Сформировать CGI-ответ. Возвращает строку.
function M.response(status, payload, extra_headers)
  local body = json.encode(payload) or L('{"ok":false,"error":{"code":"encode","message":"Ошибка формирования ответа"}}', '{"ok":false,"error":{"code":"encode","message":"Response encoding error"}}')
  local lines = {
    ("Status: %d %s"):format(status, M.STATUS_TEXT[status] or "Error"),
    "Content-Type: application/json; charset=utf-8",
    "Cache-Control: no-store",
    "X-Content-Type-Options: nosniff",
  }
  for k, v in pairs(extra_headers or {}) do lines[#lines + 1] = k .. ": " .. v end
  return table.concat(lines, "\r\n") .. "\r\n\r\n" .. body
end

return M
