local T = dofile((arg[0]:match("^(.*)/[^/]+$") or ".") .. "/t.lua")
local http = require("http")

local function env(t) return function(k) return t[k] end end
local CONF = { PANEL_HOST = "192.168.1.1", PANEL_PORT = "8088", PANEL_EXTRA_HOSTS = "my.keenetic.net" }

T.test("request: путь, метод, параметры", function()
  local r = http.request(env({ REQUEST_METHOD = "post", PATH_INFO = "/config/test/", QUERY_STRING = "lines=20&a+b=c%20d",
    CONTENT_LENGTH = "12", HTTP_HOST = "192.168.1.1:8088" }))
  T.eq(r.method, "POST")
  T.eq(r.path, "/config/test")
  T.eq(r.query.lines, "20")
  T.eq(r.query["a b"], "c d")
  T.eq(r.content_length, 12)
  T.eq(http.request(env({})).path, "/")
  T.eq(http.request(env({ PATH_INFO = "///" })).path, "/")
end)

T.test("allowed_hosts и check_host", function()
  local allowed = http.allowed_hosts(CONF)
  T.eq(allowed, { "192.168.1.1:8088", "my.keenetic.net:8088" })
  T.ok(http.check_host({ host = "192.168.1.1:8088" }, allowed))
  T.ok(http.check_host({ host = "MY.Keenetic.NET:8088" }, allowed))
  T.no(http.check_host({ host = "evil.example:8088" }, allowed))
  T.no(http.check_host({ host = "192.168.1.1" }, allowed), "без порта при порте 8088")
  T.no(http.check_host({ host = "" }, allowed))
  T.no(http.check_host({}, allowed))
  local a80 = http.allowed_hosts({ PANEL_HOST = "10.0.0.1", PANEL_PORT = "80", PANEL_EXTRA_HOSTS = "" })
  T.ok(http.check_host({ host = "10.0.0.1" }, a80))
end)

T.test("check_csrf", function()
  local allowed = http.allowed_hosts(CONF)
  local base = { x_requested_with = "xray-panel", content_type = "application/json" }
  local function with(t)
    local r = {}
    for k, v in pairs(base) do r[k] = v end
    for k, v in pairs(t) do r[k] = v end
    return r
  end
  T.ok(http.check_csrf(with({}), allowed))
  T.ok(http.check_csrf(with({ content_type = "application/json; charset=utf-8" }), allowed))
  T.no(http.check_csrf(with({ x_requested_with = false }), allowed))
  T.no(http.check_csrf(with({ x_requested_with = "XMLHttpRequest" }), allowed))
  T.no(http.check_csrf(with({ content_type = "text/plain" }), allowed))
  T.no(http.check_csrf(with({ content_type = "application/x-www-form-urlencoded" }), allowed))
  T.no(http.check_csrf(with({ content_type = "application/jsonp" }), allowed))
  T.no(http.check_csrf(with({ sec_fetch_site = "cross-site" }), allowed))
  T.no(http.check_csrf(with({ sec_fetch_site = "same-site" }), allowed))
  T.ok(http.check_csrf(with({ sec_fetch_site = "same-origin" }), allowed))
  T.no(http.check_csrf(with({ origin = "http://evil.example" }), allowed))
  T.no(http.check_csrf(with({ origin = "http://192.168.1.1:8088.evil.example" }), allowed))
  T.ok(http.check_csrf(with({ origin = "http://192.168.1.1:8088" }), allowed))
end)

T.test("read_body", function()
  local function stdin(s) return { read = function(_, n) return s:sub(1, n) end } end
  T.eq(http.read_body({ content_length = 4 }, stdin("abcdef")), "abcd")
  T.eq(http.read_body({ content_length = 0 }, stdin("")), "")
  local b, st = http.read_body({ content_length = 70000 }, stdin(""))
  T.eq(b, nil)
  T.eq(st, 413)
  b, st = http.read_body({ content_length = 10 }, stdin("abc"))
  T.eq(st, 400)
  b, st = http.read_body({ content_length = nil }, stdin(""))
  T.eq(st, 400)
end)

T.test("response", function()
  local r = http.response(409, { ok = false })
  T.match(r, "^Status: 409 Conflict\r\n")
  T.match(r, "Content%-Type: application/json; charset=utf%-8\r\n")
  T.match(r, "Cache%-Control: no%-store\r\n")
  T.match(r, "\r\n\r\n{\"ok\":false}$")
end)

T.done()
