require "../../spec_helper"

describe "utf8 library" do
  it "encodes code points" do
    run("return utf8.char(72, 0xE4, 0x20AC, 0x10FFFF, 0x7FFFFFFF)").should eq ["Hä€\u{10FFFF}\xFD\xBF\xBF\xBF\xBF\xBF"]
    run("return utf8.char()").should eq [""]
    run_error("utf8.char(-1)").should contain "bad argument #1 to 'char' (value out of range)"
  end

  it "counts characters" do
    run("return utf8.len('häö€'), utf8.len('häö€', 4), utf8.len('häö€', 3), utf8.len('häö€', -3, -1)").should eq [4, 2, nil, 1]
    run("return utf8.len('a\\xFFb')").should eq [nil, 2]
    run("return utf8.len('\\u{D800}'), utf8.len('\\u{D800}', 1, -1, true)").should eq [nil, 1]
    run_error("utf8.len('abc', 5)").should contain "initial position out of bounds"
  end

  it "decodes code points" do
    run("return utf8.codepoint('häö', 1, -1)").should eq [104, 228, 246]
    run("return utf8.codepoint('€', 1)").should eq [0x20AC]
    run_error("utf8.codepoint('\\xFF')").should contain "invalid UTF-8 code"
  end

  it "finds character offsets" do
    run("return utf8.offset('aé€', 3)").should eq [4, 6]
    run("return utf8.offset('aé€', -1)").should eq [4, 6]
    run("return utf8.offset('aé€', 0, 3)").should eq [2, 3]
    run("return utf8.offset('aé€', 5)").should eq [nil]
    run_error("utf8.offset('aé€', 1, 3)").should contain "initial position is a continuation byte"
  end

  it "iterates over characters" do
    run("local t = {} for p, c in utf8.codes('aé€') do t[#t + 1] = p .. ':' .. c end return table.concat(t, ' ')").should eq ["1:97 2:233 4:8364"]
    run_error("for _ in utf8.codes('a\\xFF') do end").should contain "invalid UTF-8 code"
  end

  it "matches one character with charpattern" do
    run("local n = 0 for _ in string.gmatch('aé€', utf8.charpattern) do n = n + 1 end return n").should eq [3]
  end
end
