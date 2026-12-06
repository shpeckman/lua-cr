require "../spec_helper"

private def key(name : String) : Lua::Str
  Lua::Str.new(name)
end

describe Lua::Table do
  it "stores and removes values of every key type" do
    t = Lua::Table.new
    other = Lua::Table.new
    t[1_i64] = key("one")
    t[2.5] = true
    t[key("k")] = 3_i64
    t[false] = other
    t[other] = 1.5
    t[1_i64].should eq key("one")
    t[2.5].should be_true
    t[key("k")].should eq 3
    t[false].as(Lua::Table).should be other
    t[other].should eq 1.5
    t[key("k")] = nil
    t[key("k")].should be_nil
  end

  it "keeps every value type in the array part" do
    lua = Lua::State.new
    lua.eval(<<-LUA).should be_true
      local f, co = function() end, coroutine.create(print)
      local values = {false, true, -7, 2.5, "s", {}, f, print, co, math.huge, 0.0, -0}
      local t = table.create(#values)
      for i = 1, #values do t[i] = values[i] end
      for i = 1, #values do
        if rawequal(t[i], values[i]) == false or math.type(t[i]) ~= math.type(values[i]) then
          return i
        end
      end
      t[2] = nil
      return #t == #values or #t == 1
      LUA
    t = Lua::Table.new(4, 0)
    items = {Lua::Str.new("x"), Lua::Table.new, 1_i64, 3.5}
    items.each_with_index { |v, i| t[i.to_i64 + 1] = v }
    items.each_with_index { |v, i| t[i.to_i64 + 1].should eq v }
    t[2_i64].as(Lua::Table).should be items[1]
  end

  it "normalizes float keys with integer values" do
    t = Lua::Table.new
    t[3.0] = key("x")
    t[3_i64].should eq key("x")
  end

  it "rejects negative sizes" do
    expect_raises(ArgumentError) { Lua::Table.new(-1, 4) }
    expect_raises(ArgumentError) { Lua::Table.new(-1, -1) }
  end

  it "rejects nil and NaN keys" do
    t = Lua::Table.new
    expect_raises(ArgumentError, "table index is nil") { t[nil] = 1_i64 }
    expect_raises(ArgumentError, "table index is NaN") { t[Float64::NAN] = 1_i64 }
  end

  it "keeps every key through many inserts and removals" do
    t = Lua::Table.new
    1000.times { |i| t[key("k#{i}")] = i.to_i64 }
    1000.times { |i| t[key("k#{i}")] = nil if i.odd? }
    1000.times do |i|
      t[key("k#{i}")].should eq(i.odd? ? nil : i)
    end
    count = 0
    t.each { count += 1 }
    count.should eq 500
  end

  it "returns the border as size" do
    t = Lua::Table.new
    (1..10).each { |i| t[i.to_i64] = i.to_i64 }
    t.size.should eq 10
    t[10_i64] = nil
    t.size.should eq 9
  end

  it "yields entries in next order" do
    t = Lua::Table.new
    t[1_i64] = key("a")
    t[2_i64] = key("b")
    entries = [] of {Lua::Value, Lua::Value}
    t.each { |k, v| entries << {k, v} }
    entries.should eq [{1_i64, key("a")}, {2_i64, key("b")}]
  end

  it "holds a metatable" do
    t = Lua::Table.new
    mt = Lua::Table.new
    t.metatable = mt
    t.metatable.should be mt
  end
end
