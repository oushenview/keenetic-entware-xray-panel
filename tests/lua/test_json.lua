local T = dofile((arg[0]:match("^(.*)/[^/]+$") or ".") .. "/t.lua")
local json = require("json")

T.test("простые значения", function()
  T.eq(json.decode("true"), true)
  T.eq(json.decode("false"), false)
  T.eq(json.decode("null"), json.null)
  T.eq(json.decode('"текст"'), "текст")
  T.eq(json.decode("  42  "), 42)
end)

T.test("целые остаются целыми, дробные — дробными", function()
  T.eq(math.type(json.decode("1080")), "integer")
  T.eq(math.type(json.decode("-7")), "integer")
  T.eq(math.type(json.decode("1.5")), "float")
  T.eq(json.decode("1e3"), 1000.0)
  T.eq(json.decode("-0.25E-2"), -0.0025)
end)

T.test("строгая грамматика чисел", function()
  for _, bad in ipairs({ "01", "-", ".5", "1.", "+1", "1e", "0x10", "NaN", "Infinity", "--1" }) do
    T.eq(json.decode(bad), nil, "должно отклоняться: " .. bad)
  end
end)

T.test("экранирование и юникод", function()
  T.eq(json.decode([["a\"b\\c\/d\n\tA"]]), 'a"b\\c/d\n\tA')
  T.eq(json.decode([["Привет"]]), "Привет")
  T.eq(json.decode([["😀"]]), "😀")
end)

T.test("одиночные суррогаты и управляющие символы отклоняются", function()
  T.eq(json.decode([["\ud83d"]]), nil)
  T.eq(json.decode([["\ude00x"]]), nil)
  T.eq(json.decode('"a\nb"'), nil)
  T.eq(json.decode('"tab\there"'), nil)
end)

T.test("некорректный UTF-8 отклоняется", function()
  T.eq(json.decode('"\xff\xfe"'), nil)
  T.eq(json.decode('"\xc3"'), nil)
  T.eq(json.decode('"\xed\xa0\x80"'), nil, "суррогат, закодированный в UTF-8")
end)

T.test("структуры и порядок ключей", function()
  local v = json.decode('{"b": 1, "a": [1, 2, {"c": null}], "z": {}}')
  T.ok(json.is_object(v))
  T.eq(json.keys(v), { "b", "a", "z" })
  T.ok(json.is_array(v.a))
  T.eq(v.a[3].c, json.null)
  T.ok(json.is_object(v.z))
  T.eq(json.encode(v), '{"b":1,"a":[1,2,{"c":null}],"z":{}}')
end)

T.test("пустые массив и объект различаются", function()
  T.eq(json.encode(json.decode("[]")), "[]")
  T.eq(json.encode(json.decode("{}")), "{}")
  T.eq(json.encode(json.array()), "[]")
  T.eq(json.encode({}), "{}")
end)

T.test("лишние запятые и мусор отклоняются", function()
  for _, bad in ipairs({ "[1,]", '{"a":1,}', "[1 2]", '{"a" 1}', "{a:1}", "[1]x", "", "   ", "'s'" }) do
    T.eq(json.decode(bad), nil, "должно отклоняться: " .. bad)
  end
end)

T.test("сообщение об ошибке с позицией", function()
  local v, err = json.decode('{\n  "a": 1,\n  "b": ?\n}')
  T.eq(v, nil)
  T.match(err, "строка 3")
end)

T.test("комментарии — только с opts.comments", function()
  local text = '// заголовок\n{\n  # решётка\n  "a": 1, /* блок */ "b": "//не комментарий"\n}\n'
  T.eq(json.decode(text), nil)
  local v = json.decode(text, { comments = true })
  T.eq(v.a, 1)
  T.eq(v.b, "//не комментарий")
  T.eq(json.decode("/* незакрытый", { comments = true }), nil)
end)

T.test("BOM в начале пропускается", function()
  T.eq(json.decode('\239\187\191{"a":1}').a, 1)
end)

T.test("ограничение глубины", function()
  T.eq(json.decode(string.rep("[", 200) .. string.rep("]", 200)), nil)
  T.ok(json.decode(string.rep("[", 50) .. string.rep("]", 50)))
end)

T.test("encode: числа", function()
  T.eq(json.encode(1080), "1080")
  T.eq(json.encode(2.0), "2")
  T.eq(json.encode(0.5), "0.5")
  T.eq(json.encode(0 / 0), nil)
  T.eq(json.encode(math.huge), nil)
end)

T.test("encode: строки экранируются", function()
  T.eq(json.encode('a"b\\c\n\1'), '"a\\"b\\\\c\\n\\u0001"')
  T.eq(json.encode("Привет"), '"Привет"')
end)

T.test("encode: json.obj сохраняет порядок и пропускает nil", function()
  T.eq(json.encode(json.obj("z", 1, "a", nil, "m", "x")), '{"z":1,"m":"x"}')
end)

T.test("encode: отступы", function()
  T.eq(json.encode(json.obj("a", json.arr(1, 2), "b", json.obj()), { indent = "  " }),
    '{\n  "a": [\n    1,\n    2\n  ],\n  "b": {}\n}')
end)

T.test("encode: циклы отклоняются", function()
  local t = {}
  t.self = t
  T.eq(json.encode(t), nil)
end)

T.test("json.set сохраняет порядок нового ключа", function()
  local o = json.decode('{"a":1}')
  json.set(o, "b", 2)
  json.set(o, "a", 3)
  T.eq(json.encode(o), '{"a":3,"b":2}')
end)

T.test("круговая проверка", function()
  local src = '{"log":{"access":"none"},"n":[1,2.5,-3],"s":"\\u0000x","t":true,"f":false,"z":null}'
  local v = json.decode(src)
  T.eq(json.encode(json.decode(json.encode(v))), json.encode(v))
end)

T.done()
