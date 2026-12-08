require "../spec_helper"

module ExposeSpec
  alias Coord = Int32

  @[Lua::Expose]
  class Point
    property x : Coord
    property y : Coord = 0
    getter? visible : Bool = true

    @[Lua::Member(ignore: true)]
    property secret = "hidden"

    def initialize(@x = 0, @y = 0)
    end

    def move(dx : Coord, dy : Coord = 0) : self
      @x += dx
      @y += dy
      self
    end

    def distance(other : self) : Int32
      (other.x - x).abs + (other.y - y).abs
    end

    def coords : {Int32, Int32}
      {x, y}
    end

    def label=(text : String)
      @secret = text
    end

    def reset : Nil
      @x = @y = 0
    end

    def fail(message : String)
      raise ArgumentError.new(message)
    end

    def describe(value : Int32) : String
      "int #{value}"
    end

    def describe(value : String, times : Int32) : String
      value * times
    end

    def each(& : Int32 ->)
      yield x
    end

    @[Lua::Member(name: "is_origin")]
    def origin? : Bool
      x == 0 && y == 0
    end

    @[Lua::Member(property: true)]
    def norm : Int32
      x.abs + y.abs
    end

    @[Lua::Member(ignore: true)]
    def internal : Int32
      1
    end

    @[Lua::Member(ignore: true)]
    def clear_y : Nil
      @y = 0
    end

    def +(other : self) : Point
      Point.new(x + other.x, y + other.y)
    end

    def to_s(io : IO) : Nil
      io << "Point(" << x << ", " << y << ")"
    end

    private def hidden : Int32
      0
    end
  end

  @[Lua::Expose]
  class Point3 < Point
    property z : Int32 = 0

    def depth : Int32
      z
    end
  end

  class Pixel < Point
    def color : String
      "red"
    end
  end

  @[Lua::Expose]
  class Box(T)
    getter items = [] of T

    def push(item : T) : self
      @items << item
      self
    end
  end
end

private def lua_with_point : {Lua::State, ExposeSpec::Point}
  lua = Lua::State.new
  point = ExposeSpec::Point.new(3, 4)
  lua["p"] = point
  {lua, point}
end

private def pcall_message(lua : Lua::State, source : String) : String
  lua.eval("local ok, err = pcall(function() #{source} end); assert(not ok); return err", "=test", as: String)
end

describe Lua::Expose do
  it "converts objects to userdata and back" do
    lua, point = lua_with_point
    lua.eval("return type(p)", as: String).should eq "userdata"
    lua["p", as: ExposeSpec::Point].should be point
    lua.eval("return p:move(1)", as: ExposeSpec::Point).should be point
  end

  it "reads and writes properties" do
    lua, point = lua_with_point
    lua.eval("return p.x, p.y, p.visible", as: Tuple(Int32, Int32, Bool)).should eq({3, 4, true})
    lua.eval("p.x = 10; p.y = '5'")
    {point.x, point.y}.should eq({10, 5})
    lua.eval("p.label = 'tag'")
    point.secret.should eq "tag"
    lua.eval("return p.norm", as: Int32).should eq 15
  end

  it "calls methods" do
    lua, point = lua_with_point
    lua.eval("p:move(1, 1); return p:coords()", as: Tuple(Int32, Int32)).should eq({4, 5})
    lua.eval("p:move(1); return p.x, p.y", as: Tuple(Int32, Int32)).should eq({5, 5})
    lua.eval("return p:distance(p)", as: Int32).should eq 0
    lua.eval("return select('#', p:reset())", as: Int32).should eq 0
    lua.eval("return p:is_origin()", as: Bool).should be_true
    point.x.should eq 0
  end

  it "selects overloads by arity and argument types" do
    lua, _ = lua_with_point
    lua.eval("return p:describe(1), p:describe('ab', 2)", as: Tuple(String, String)).should eq({"int 1", "abab"})
    pcall_message(lua, "p:describe('x')").should eq "test:1: bad argument #1 to 'describe' (number expected, got string)"
  end

  it "hides ignored, private, block and operator members" do
    lua, _ = lua_with_point
    %w[secret internal clear_y hidden each initialize to_s].each do |name|
      lua.eval("return p.#{name}").should be_nil
    end
    lua.eval("return p['+']").should be_nil
  end

  it "raises Lua errors for bad arguments and assignments" do
    lua, _ = lua_with_point
    pcall_message(lua, "p:move('x')").should eq "test:1: bad argument #1 to 'move' (number expected, got string)"
    pcall_message(lua, "p.move(1)").should eq "test:1: bad argument #1 to 'move' (ExposeSpec::Point expected, got number)"
    pcall_message(lua, "p:distance({})").should eq "test:1: bad argument #1 to 'distance' (ExposeSpec::Point expected, got table)"
    pcall_message(lua, "p.x = 'a'").should eq "test:1: bad value for field 'x' (number expected, got string)"
    pcall_message(lua, "p.visible = false").should eq "test:1: cannot set field 'visible' of ExposeSpec::Point"
    pcall_message(lua, "p.z = 1").should eq "test:1: cannot set field 'z' of ExposeSpec::Point"
  end

  it "turns exceptions into Lua errors" do
    lua, _ = lua_with_point
    lua.eval("return pcall(p.fail, p, 'nope')", as: Tuple(Bool, String)).should eq({false, "nope"})
    error = expect_raises(Lua::RuntimeError, "nope") { lua.eval("p:fail('nope')") }
    error.cause.should be_a ArgumentError
  end

  it "supports tostring, __name and equality" do
    lua, _ = lua_with_point
    lua["q"] = ExposeSpec::Point.new
    lua.eval("return tostring(p)", as: String).should eq "Point(3, 4)"
    lua.eval("return p == p, p == q, getmetatable(p).__name", as: Tuple(Bool, Bool, String))
      .should eq({true, false, "ExposeSpec::Point"})
    pcall_message(lua, "return #p").should eq "test:1: attempt to get length of a ExposeSpec::Point value (global 'p')"
  end

  it "shares one metatable per state and class" do
    lua, _ = lua_with_point
    lua["q"] = ExposeSpec::Point.new
    lua.eval("return getmetatable(p) == getmetatable(q)", as: Bool).should be_true
  end

  it "inherits members of exposed ancestors" do
    lua = Lua::State.new
    point = ExposeSpec::Point3.new(1, 2)
    point.z = 3
    lua["p"] = point
    lua.eval("return p.x, p:depth(), p:move(1).x, getmetatable(p).__name", as: Tuple(Int32, Int32, Int32, String))
      .should eq({1, 3, 2, "ExposeSpec::Point3"})
    lua.eval("return p", as: ExposeSpec::Point).should be point
  end

  it "converts subclasses that are not exposed like their exposed ancestor" do
    lua = Lua::State.new
    pixel = ExposeSpec::Pixel.new(1, 1)
    lua["px"] = pixel
    lua.eval("return px.x, px.color", as: Tuple(Int32, Nil)).should eq({1, nil})
    lua.eval("return px", as: ExposeSpec::Pixel).should be pixel
    expect_raises(Lua::ConversionError, "ExposeSpec::Point3 expected, got ExposeSpec::Point") do
      lua.eval("return px", as: ExposeSpec::Point3)
    end
  end

  it "exposes generic classes" do
    lua = Lua::State.new
    box = ExposeSpec::Box(String).new
    lua["box"] = box
    lua.eval("box:push('a'):push('b'); return #box.items", as: Int32).should eq 2
    box.items.should eq ["a", "b"]
  end

  it "constructs objects through the class's new" do
    lua = Lua::State.new
    lua["Point"] = ExposeSpec::Point
    lua["Point3"] = ExposeSpec::Point3
    lua["Box"] = ExposeSpec::Box(String)
    lua.eval("return Point.new().x, Point.new(5).x, Point.new(1, 2):coords()", as: Tuple(Int32, Int32, Int32, Int32))
      .should eq({0, 5, 1, 2})
    lua.eval("return getmetatable(Point3.new(1)).__name, #Box.new():push('a').items", as: Tuple(String, Int32))
      .should eq({"ExposeSpec::Point3", 1})
    lua.eval("return Point.new(7)", as: ExposeSpec::Point).x.should eq 7
    pcall_message(lua, "Point.new('a')").should contain "bad argument #1 to 'new' (number expected, got string)"
  end

  it "rejects other values when converting back" do
    lua = Lua::State.new
    expect_raises(Lua::ConversionError, "ExposeSpec::Point expected, got number") do
      lua.eval("return 1", as: ExposeSpec::Point)
    end
    lua["box"] = ExposeSpec::Box(Int32).new
    expect_raises(Lua::ConversionError, "ExposeSpec::Point expected, got ExposeSpec::Box(Int32)") do
      lua.eval("return box", as: ExposeSpec::Point)
    end
  end
end

module ExposeSpec
  class Tagged(T) < Point
  end
end

describe Lua::Userdata do
  it "returns the wrapped object of a type or its subclasses" do
    point = ExposeSpec::Tagged(Int32).new
    userdata = Lua::Userdata.new(point)
    userdata.object?(ExposeSpec::Point).should be point
    userdata.object?(ExposeSpec::Tagged(Int32)).should be point
    userdata.object?(ExposeSpec::Tagged(String)).should be_nil
    userdata.object?(ExposeSpec::Point3).should be_nil
    userdata.object?(String).should be_nil
    Lua::Userdata.new.object?(ExposeSpec::Point).should be_nil
  end
end
