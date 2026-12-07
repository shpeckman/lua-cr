require "../../spec_helper"

describe "os library" do
  it "formats dates" do
    run("return os.date('!%Y-%m-%d %H:%M:%S', 86400 * 365), os.date('!%H', 3600 * 5)").should eq ["1971-01-01 00:00:00", "05"]
  end

  it "returns date tables" do
    run(<<-LUA).should eq [1970, 1, 1, 0, 1, 5, false]
      local t = os.date("!*t", 0)
      return t.year, t.month, t.day, t.hour, t.yday, t.wday, t.isdst
      LUA
  end

  it "rejects invalid conversions" do
    run_error("os.date('%Q')").should contain "bad argument #1 to 'date' (invalid conversion specifier '%Q')"
  end

  it "converts date tables to times" do
    run(<<-LUA).should eq [86400, 1, 2, 12]
      local a = os.time({year = 2000, month = 1, day = 1, hour = 0})
      local b = os.time({year = 2000, month = 1, day = 2, hour = 0})
      local t = {year = 2000, month = 1, day = 32}
      os.time(t)
      return b - a, t.day, t.month, t.hour
      LUA
  end

  it "checks the fields of date tables" do
    run_error("os.time({year = 2000})").should contain "field 'month' missing in date table"
    run_error("os.time({year = 2000, month = 1.5, day = 1})").should contain "field 'month' is not an integer"
  end

  it "returns the current time and the processor time" do
    run("return math.type(os.time()), math.type(os.clock()), os.difftime(10, 4)").should eq ["integer", "float", 6.0]
  end
end
