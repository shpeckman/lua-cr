module Lua
  # Any value a Lua program can hold.
  #
  # Lua integers are `Int64`, floats are `Float64` and strings are `Str`
  # (Lua strings are byte strings and need not be valid UTF-8).
  alias Value = Nil | Bool | Int64 | Float64 | Str | Table | Function | Userdata | Coroutine

  # Returns the Lua type name of *value*, as the `type` function reports it.
  def self.type_name(value : Value) : String
    Values.type_name(value)
  end

  # Returns `false` when *value* is `nil` or `false`, and `true` otherwise.
  def self.truthy?(value : Value) : Bool
    Values.truthy?(value)
  end

  # Operations on `Value` shared by the compiler, the VM and the libraries.
  private module Values
    TYPE_NAMES = {"no value", "nil", "boolean", "userdata", "number", "string", "table", "function", "userdata", "thread"}

    @[AlwaysInline]
    def self.truthy?(v : Value) : Bool
      !(v.nil? || v == false)
    end

    @[AlwaysInline]
    def self.falsy?(v : Value) : Bool
      v.nil? || v == false
    end

    def self.type_name(v : Value) : String
      case v
      in Nil            then "nil"
      in Bool           then "boolean"
      in Int64, Float64 then "number"
      in Str            then "string"
      in Table          then "table"
      in Function       then "function"
      in Userdata       then "userdata"
      in Coroutine      then "thread"
      end
    end

    # Raw equality (no metamethods), as `rawequal` defines it.
    def self.raw_equal?(a : Value, b : Value) : Bool
      case a
      when Int64
        case b
        when Int64   then a == b
        when Float64 then Numbers.float_to_int?(b) == a
        else              false
        end
      when Float64
        case b
        when Float64 then a == b
        when Int64   then Numbers.float_to_int?(a) == b
        else              false
        end
      when Str
        b.is_a?(Str) && a == b
      when Nil
        b.nil?
      when Bool
        b.is_a?(Bool) && a == b
      when Reference
        b.is_a?(Reference) && a.same?(b)
      else
        false
      end
    end
  end
end
