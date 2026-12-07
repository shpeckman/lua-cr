require "../../spec_helper"

describe "string library" do
  it "is the __index of strings" do
    run("return ('abc'):len(), ('%d'):format(7), getmetatable('').__index == string").should eq [3, "7", true]
  end

  it "measures, reverses and changes case" do
    run("return string.len(''), string.len('a\\0b'), string.len(10)").should eq [0, 3, 2]
    run("return string.reverse('abc'), string.reverse(''), string.lower('AbC1\\200'), string.upper('aBc1\\200')").should eq ["cba", "", "abc1\xC8", "ABC1\xC8"]
  end

  it "extracts substrings" do
    run("local s = 'hello' return s:sub(2), s:sub(-3), s:sub(2, -2), s:sub(0), s:sub(10), s:sub(-100, 2), s:sub(3, 2)").should eq ["ello", "llo", "ell", "hello", "", "he", ""]
    run("local s = 'hello' return s:sub(-9223372036854775807 - 1, 9223372036854775807), s:sub(9223372036854775807)").should eq ["hello", ""]
    run("return pcall(string.sub, 'x', 1.5)").should eq [false, "bad argument #2 to 'string.sub' (number has no integer representation)"]
  end

  it "repeats strings" do
    run("return ('ab'):rep(3), ('ab'):rep(3, ','), ('ab'):rep(0), ('ab'):rep(-1, 'x'), ('ab'):rep(1, 'x'), (''):rep(3, '-')").should eq ["ababab", "ab,ab,ab", "", "", "ab", "--"]
    run("return pcall(string.rep, 'aa', 9223372036854775807)").should eq [false, "resulting string too large"]
    run("return pcall(string.rep, 'x', 9223372036854775807, ',')").should eq [false, "resulting string too large"]
  end

  it "converts bytes and characters" do
    run("return string.byte('hello'), string.byte('hello', 2, 4)").should eq [104, 101, 108, 108]
    run("return string.byte('hello', -1), string.byte(''), select('#', string.byte('hi', 3))").should eq [111, nil, 0]
    run("return string.char(), string.char(72, 105), string.char(0, 255) == '\\0\\255'").should eq ["", "Hi", true]
    run("return pcall(string.char, 256)").should eq [false, "bad argument #1 to 'string.char' (value out of range)"]
    run("return pcall(string.char, 65, -1)").should eq [false, "bad argument #2 to 'string.char' (value out of range)"]
    run("return pcall(string.byte, 'x', {})").should eq [false, "bad argument #2 to 'string.byte' (number expected, got table)"]
  end

  it "dumps functions as reference Lua does" do
    header = "\eLuaU\x00\x19\x93\r\n\x1A\n\x04\x88\xA9\xFF\xFF\x04xV4\x12\x08\x88\xA9\xFF\xFF\xFF\xFF\xFF\xFF\x08\x00\x00\x00\x00\x00\x28w\xC0\x01"
    run("return string.dump(load('return 1', '=x'))").should eq [
      header + "\x00\x00\x00\x01\x02\x04\x00S\x00\x00\x00\x01\x00\x00\x80F\x00\x02\x01F\x00\x01\x01\x00\x01\x01\x00\x00\x00\x03=x\x00\x04\x01\x00\x00\x00\x00\x00\x01\x05_ENV\x00",
    ]
    run("return string.dump(load(\"local a = 'k' return a, 'k'\", '=x'), true)").should eq [
      header + "\x00\x00\x00\x01\x03\x06\x00S\x00\x00\x00\x03\x00\x00\x00\x80\x00\x00\x00\x03\x01\x00\x00\xC6\x00\x03\x01\xC6\x00\x01\x01\x01\x04\x02k\x00\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00",
    ]
  end

  it "dumps functions that load back" do
    run("local f = load(string.dump(function(...) local t = {...} return #t, ... end)) return f(1, 2, 3)", BINARY).should eq [3, 1, 2, 3]
    run("local f = load(string.dump(function() local x x = x + 1 end)) return pcall(f)", BINARY).should eq [false, "spec:1: attempt to perform arithmetic on a nil value (local 'x')"]
    run("local f = load(string.dump(function() local x x = x + 1 end, true)) return pcall(f)", BINARY).should eq [false, "?:?: attempt to perform arithmetic on a nil value"]
  end

  it "dumps only Lua functions" do
    run("return pcall(string.dump, print)").should eq [false, "bad argument #1 to 'string.dump' (Lua function expected)"]
    run("return pcall(string.dump)").should eq [false, "bad argument #1 to 'string.dump' (Lua function expected)"]
  end

  it "coerces strings in arithmetic" do
    run("return '10' + 1, '3' * '4', '2' ^ 2, -'2', '7' // 2, '7.0' % 2, '1e1' / 4, '0x10' + 0, ' 10 ' - 1").should eq [11, 12, 4.0, -2, 3, 1.0, 2.5, 16, 9]
    run("return math == nil or math.type('10' + 0) == 'integer', '10' % '3', '-7' // '2'").should eq [true, 1, -4]
  end

  it "reports arithmetic on non-numeric strings" do
    run_error("return 'abc' + 1").should eq "spec:1: attempt to add a 'string' with a 'number'"
    run("return pcall(function() return -'x' end)").should eq [false, "spec:1: attempt to unm a 'string' with a 'string'"]
    run("return pcall(function() return 'a' + {} end)").should eq [false, "spec:1: attempt to add a 'string' with a 'table'"]
    run("return pcall(function() return '10' % '0' end)").should eq [false, "attempt to perform 'n%0'"]
    run("return pcall(function() return '10' // 0 end)").should eq [false, "attempt to divide by zero"]
    run("return pcall(function() return '3' & 1 end)").should eq [false, "spec:1: attempt to perform bitwise operation on a string value (constant '3')"]
  end

  it "defers to the metamethod of the other operand" do
    run(<<-LUA).should eq ["add", "add", "unm"]
      local t = setmetatable({}, {__add = function() return "add" end, __unm = function() return "unm" end})
      return "x" + t, "1" + t, -t
      LUA
  end

  it "finds plain substrings" do
    run("return string.find('hello world', 'wor')").should eq [7, 9]
    run("return string.find('hello', ''), string.find('hello', '', 10), string.find('hello', '', 6)").should eq [1, nil, 6, 5]
    run("return string.find('a+b', '+', 1, true), string.find('abc', 'b', -1), string.find('a\\0b', '\\0')").should eq [2, nil, 2, 2]
  end

  it "finds patterns with captures" do
    run("return string.find('hello', '(l)(l)')").should eq [3, 4, "l", "l"]
    run("return string.find('hello', '()ll()')").should eq [3, 4, 3, 5]
    run("return string.find('hello', '^h'), string.find('hello', '^e')").should eq [1, nil]
  end

  it "matches character classes" do
    run(<<-LUA).should eq ["a52 c33 d10 g94 l26 p32 s6 u26 w62 x22 A204 C223 D246 G162 L230 P224 S250 U230 W194 X234"]
      local out = {}
      for _, c in ipairs{"a","c","d","g","l","p","s","u","w","x","A","C","D","G","L","P","S","U","W","X"} do
        local n = 0
        for i = 0, 255 do if string.char(i):find("%" .. c) then n = n + 1 end end
        out[#out + 1] = c .. n
      end
      local s = out[1]
      for i = 2, #out do s = s .. " " .. out[i] end
      return s
      LUA
    run("return string.match('\\0a', '%z'), string.match('abc', '[^a]+'), string.match('a-b', '[a-]+'), string.match('a]b', '[]]')").should eq ["\0", "bc", "a-", "]"]
    run("return string.find('-', '[a%-z]'), string.find('b', '[a-%%]'), string.match('x5', '[%d]')").should eq [1, nil, "5"]
  end

  it "matches repetitions, anchors and special items" do
    run("return string.match('hello', '.-l'), string.match('hello', '.*l'), string.match('hello', 'l+'), string.match('hello', 'x?h')").should eq ["hel", "hell", "ll", "h"]
    run("return string.match('f(a(b)c)d', '%b()'), string.match('THE (quick) fox', '%f[%a]%a+', 5), string.match('he$llo', 'e$l')").should eq ["(a(b)c)", "quick", "e$l"]
    run("return string.match('abcabc', '(abc)%1'), string.match(\"x = 'hi'\", \"(['\\\"])(.-)%1\")").should eq ["abc", "'", "hi"]
    run("return string.match('  x', '^%s*()'), string.match('  hello  ', '^%s*(.-)%s*$')").should eq [3, "hello"]
  end

  it "iterates with gmatch" do
    run(<<-LUA).should eq ["one;two;three;", "a1;b2;", "[][][][]", "two;three;", "three;", "", ""]
      local function collect(f, ...)
        local s = ""
        for a, b in f(...) do s = s .. (b and a .. b or "[" .. a .. "]") end
        return s
      end
      local function words(...) local s = "" for w in string.gmatch(...) do s = s .. w .. ";" end return s end
      return words("one two three", "%a+"), collect(string.gmatch, "a=1, b=2", "(%w+)=(%w+)"):gsub("(%w%d)", "%1;"),
        collect(string.gmatch, "abc", ""), words("one two three", "%a+", 5), words("one two three", "%a+", -5),
        collect(string.gmatch, "abc", "", 10), collect(string.gmatch, "hello", "^h")
      LUA
  end

  it "substitutes with strings" do
    run("return string.gsub('hello world', 'o', '0')").should eq ["hell0 w0rld", 2]
    run("return string.gsub('hello', '', '-')").should eq ["-h-e-l-l-o-", 6]
    run("return string.gsub('hello world', '(%w+)', '<%1>')").should eq ["<hello> <world>", 2]
    run("return string.gsub('abc', '%w', '%%%0')").should eq ["%a%b%c", 3]
    run("return string.gsub('hello', '', 'x', 2), string.gsub('aaa', '^a', 'x')").should eq ["xhxello", "xaa", 1]
    run("return string.gsub('abc', 'b', 5), string.gsub(123, 2, 9)").should eq ["a5c", "193", 1]
  end

  it "substitutes with tables and functions" do
    run("return string.gsub('$name is $age', '%$(%w+)', {name = 'bob', age = 42})").should eq ["bob is 42", 2]
    run("return string.gsub('$x $y', '%$(%w+)', {x = false})").should eq ["$x $y", 2]
    run("return string.gsub('abc', '%w', function(c) return c:upper() .. '.' end)").should eq ["A.B.C.", 3]
    run("return string.gsub('abc', '(a)(b)(c)', function(a, b, c) return c .. b .. a end)").should eq ["cba", 1]
    run("return string.gsub('hello', 'l+', function() return 1.5 end)").should eq ["he1.5o", 1]
  end

  it "reports gsub errors" do
    run("return pcall(string.gsub, 'abc', '(b)', '%2')").should eq [false, "invalid capture index %2"]
    run("return pcall(string.gsub, 'abc', 'b', '%x')").should eq [false, "invalid use of '%' in replacement string"]
    run("return pcall(string.gsub, 'abc', 'b')").should eq [false, "bad argument #3 to 'string.gsub' (string/function/table expected, got no value)"]
    run("return pcall(string.gsub, 'abc', 'b', 'x', 'y')").should eq [false, "bad argument #4 to 'string.gsub' (number expected, got string)"]
    run("return pcall(string.gsub, 'abc', 'b', {b = {}})").should eq [false, "invalid replacement value (a table)"]
  end

  it "reports malformed patterns" do
    {
      "%"    => "malformed pattern (ends with '%')",
      "(%1)" => "invalid capture index %1",
      "[a"   => "malformed pattern (missing ']')",
      "%b"   => "malformed pattern (missing arguments to '%b')",
      "%fx"  => "missing '[' after '%f' in pattern",
      "(()"  => "unfinished capture",
      "a)"   => "invalid pattern capture",
    }.each do |pattern, message|
      run("return pcall(string.match, 'a', ...)".sub("...", pattern.inspect)).should eq [false, message]
    end
  end

  it "limits captures and recursion" do
    run("return pcall(string.match, string.rep('a', 40), string.rep('(a)', 33))").should eq [false, "too many captures"]
    run("return pcall(string.match, string.rep('a', 300), string.rep('a?', 300) .. string.rep('a', 300))").should eq [false, "pattern too complex"]
  end

  it "formats integers" do
    run("return string.format('%d %i %u %5d %-5d| %05d %+d % d %.3d', 1, -2, 3, 42, 42, 42, 42, 42, 7)").should eq ["1 -2 3    42 42   | 00042 +42  42 007"]
    run("return string.format('%x %X %o %#x %#o %08x', 255, 255, 8, 255, 8, 255)").should eq ["ff FF 10 0xff 010 000000ff"]
    run("return string.format('%d %x %u', -9223372036854775807 - 1, -1, -1)").should eq ["-9223372036854775808 ffffffffffffffff 18446744073709551615"]
    run("return string.format('%d', 3.0), string.format('%x', '16')").should eq ["3", "10"]
    run("return pcall(string.format, '%d', 1.5)").should eq [false, "bad argument #2 to 'string.format' (number has no integer representation)"]
  end

  it "formats floats" do
    run("return string.format('%e %E %.3e %10.2e', 12345.678, 0.000123, 1.5, -1.5)").should eq ["1.234568e+04 1.230000E-04 1.500e+00  -1.50e+00"]
    run("return string.format('%f %.0f %.3f %10.2f %#.0f %010.3f', 3.14159, 2.5, 1/3, -1.005, 3.0, -3.14159)").should eq ["3.141590 2 0.333      -1.00 3. -00003.142"]
    run("return string.format('%g %G %.3g %#g %g', 100000, 1e-10, 1234567, 1.0, 1e16)").should eq ["100000 1E-10 1.23e+06 1.00000 1e+16"]
    run("return string.format('%a %A %.1a %+a', 1.0, 255.5, 3.0, 2.0)").should eq ["0x1p+0 0X1.FFP+7 0x1.8p+1 +0x1p+1"]
    run("return string.format('%f %e %g', 1/0, -1/0, -0.0)").should eq ["inf -inf -0"]
    run("return #string.format('%99.99f', -1e308)").should eq [410]
  end

  it "formats characters and strings" do
    run("return string.format('%c%c%c', 76, 117, 97), string.format('%5c|%-5c|', 65, 66), string.format('%c', 0) == '\\0'").should eq ["Lua", "    A|B    |", true]
    run("return string.format('%s %s %s %s %s', 'x', 1, 1.5, true, nil)").should eq ["x 1 1.5 true nil"]
    run("return string.format('%10s|%-10s|%.2s|%5.1s|', 'abc', 'abc', 'abc', 'abc')").should eq ["       abc|abc       |ab|    a|"]
    run("return string.format('%s', setmetatable({}, {__tostring = function() return 'T' end}))").should eq ["T"]
    run("return #string.format('%-5s', string.rep('x', 200)), string.format('%s\\0%s', 'a', 'b')").should eq [200, "a\0b"]
    run("return string.format('%%'), string.format('%5.2f%%', 99.5), string.format('')").should eq ["%", "99.50%", ""]
    run("return pcall(string.format, '%10s', 'a\\0b')").should eq [false, "bad argument #2 to 'string.format' (string contains zeros)"]
  end

  it "formats literals with %q" do
    run("return string.format('%q', 'a\\n\"b\"\\\\\\0\\1\\0012\\r\\127')").should eq ["\"a\\\n\\\"b\\\"\\\\\\0\\1\\0012\\13\\127\""]
    run("return string.format('%q %q %q %q', 1, -9223372036854775807 - 1, 1.5, 0.1)").should eq ["1 0x8000000000000000 0x1.8p+0 0x1.999999999999ap-4"]
    run("return string.format('%q %q %q %q %q', 1/0, -1/0, 0/0, true, nil)").should eq ["1e9999 -1e9999 (0/0) true nil"]
    run("return load(string.format('return %q', '\\0\\1\\0023\\5\\0009\\200'))() == '\\0\\1\\0023\\5\\0009\\200'").should eq [true]
    run("return pcall(string.format, '%q', {})").should eq [false, "bad argument #2 to 'string.format' (value has no literal form)"]
    run("return pcall(string.format, '%10q', 1)").should eq [false, "specifier '%q' cannot have modifiers"]
  end

  it "formats pointers" do
    run("return string.format('%p', 1), string.format('%10p|', true), string.format('%-8p|', nil)").should eq ["(null)", "    (null)|", "(null)  |"]
    run("local t = {} return string.format('%p', t) == string.format('%p', t), string.format('%p', {}) == string.format('%p', {})").should eq [true, false]
    run("return string.format('%p', 'abc') == string.format('%p', 'a' .. 'bc'), #string.format('%30p', print)").should eq [true, 30]
    run("local a, b = string.rep('a', 300), string.rep('a', 300) return string.format('%p', a) ~= string.format('%p', b)").should eq [true]
  end

  it "reports invalid conversions" do
    {
      "%F"                        => "invalid conversion '%F' to 'format'",
      "%y"                        => "invalid conversion '%y' to 'format'",
      "%"                         => "invalid conversion '%' to 'format'",
      "%10\0d"                    => "invalid conversion '%10' to 'format'",
      "%0100d"                    => "invalid conversion specification: '%0100d'",
      "%.100d"                    => "invalid conversion specification: '%.100d'",
      "%5.3c"                     => "invalid conversion specification: '%5.3c'",
      "%#d"                       => "invalid conversion specification: '%#d'",
      "%+x"                       => "invalid conversion specification: '%+x'",
      "%-----------------------d" => "invalid format (too long)",
    }.each do |format, message|
      run("return pcall(string.format, ..., 1)".sub("...", format.inspect.gsub("\\u0000", "\\0"))).should eq [false, message]
    end
    run("return pcall(string.format, '%d')").should eq [false, "bad argument #2 to 'string.format' (no value)"]
  end

  it "packs and unpacks integers" do
    run("return string.pack('i4', 1) == '\\1\\0\\0\\0', string.pack('>i4', 1) == '\\0\\0\\0\\1', string.pack('<i3', -2) == '\\254\\255\\255'").should eq [true, true, true]
    run("return string.unpack('<i4', string.pack('<i4', -100)), string.unpack('>I2', '\\1\\2')").should eq [-100, 258, 3]
    run("return string.unpack('b', '\\255'), string.unpack('B', '\\255')").should eq [-1, 255, 2]
    run("return string.unpack('<i16', string.pack('<i16', -12345)), string.pack('>i16', -3) == string.rep('\\255', 15) .. '\\253'").should eq [-12345, true]
    run("return string.unpack('<I8', string.rep('\\255', 8))").should eq [-1, 9]
  end

  it "packs and unpacks floats and strings" do
    run("return string.unpack('f d n', string.pack('f d n', 0.25, 1e100, -1/0))").should eq [0.25, 1e100, -Float64::INFINITY, 21]
    run("return string.unpack('z z', 'ab\\0cd\\0')").should eq ["ab", "cd", 7]
    run("return string.unpack('s1 >s2', '\\2ab\\0\\1c')").should eq ["ab", "c", 7]
    run("return string.pack('c5', 'ab') == 'ab\\0\\0\\0', string.unpack('c3', 'abcdef')").should eq [true, "abc", 4]
  end

  it "aligns and measures formats" do
    run("return string.pack('!4 b i4', 1, 2) == '\\1\\0\\0\\0\\2\\0\\0\\0', string.pack('b Xi4 b', 1, 2) == '\\1\\2'").should eq [true, true]
    run("return string.packsize('i4'), string.packsize('!8 b d'), string.packsize('c10 i3'), string.packsize(''), string.packsize('!bXi16')").should eq [4, 16, 13, 0, 16]
    run("return string.unpack('b', 'abc', -1), string.unpack('', 'abc', 4)").should eq [99, 4]
  end

  it "reports pack errors" do
    run("return pcall(string.pack, 'i17', 1)").should eq [false, "integral size (17) out of limits [1,16]"]
    run("return pcall(string.pack, 'c', 1)").should eq [false, "missing size for format option 'c'"]
    run("return pcall(string.pack, 'w', 1)").should eq [false, "invalid format option 'w'"]
    run("return pcall(string.pack, '!3i3', 1)").should eq [false, "bad argument #1 to 'string.pack' (format asks for alignment not power of 2)"]
    run("return pcall(string.pack, 'X', 1)").should eq [false, "bad argument #1 to 'string.pack' (invalid next option for option 'X')"]
    run("return pcall(string.pack, 'i2', 40000)").should eq [false, "bad argument #2 to 'string.pack' (integer overflow)"]
    run("return pcall(string.pack, 'I2', -1)").should eq [false, "bad argument #2 to 'string.pack' (unsigned overflow)"]
    run("return pcall(string.pack, 's1', string.rep('x', 256))").should eq [false, "bad argument #2 to 'string.pack' (string length does not fit in given size)"]
    run("return pcall(string.pack, 'c2', 'abc')").should eq [false, "bad argument #2 to 'string.pack' (string longer than given size)"]
    run("return pcall(string.pack, 'z', 'a\\0b')").should eq [false, "bad argument #2 to 'string.pack' (string contains zeros)"]
    run("return pcall(string.pack, 'i4 i4', 1)").should eq [false, "bad argument #3 to 'string.pack' (number expected, got nil)"]
    run("return pcall(string.packsize, 's')").should eq [false, "bad argument #1 to 'string.packsize' (variable-length format)"]
  end

  it "reports unpack errors" do
    run("return pcall(string.unpack, 'i16', string.rep('\\255', 8) .. string.rep('\\0', 8))").should eq [false, "16-byte integer does not fit into Lua Integer"]
    run("return pcall(string.unpack, 'z', 'abc')").should eq [false, "bad argument #2 to 'string.unpack' (unfinished string for format 'z')"]
    run("return pcall(string.unpack, 'i4', 'abc')").should eq [false, "bad argument #2 to 'string.unpack' (data string too short)"]
    run("return pcall(string.unpack, 'i4', 'abcd', 6)").should eq [false, "bad argument #3 to 'string.unpack' (initial position out of string)"]
  end
end
