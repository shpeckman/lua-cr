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
    t[2.5].should eq true
    t[key("k")].should eq 3
    t[false].as(Lua::Table).should be other
    t[other].should eq 1.5
    t[key("k")] = nil
    t[key("k")].should be_nil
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
