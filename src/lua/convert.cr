module Lua
  # Raised when a value cannot be converted between Lua and Crystal.
  #
  # When the arguments of a Crystal function called from Lua do not convert,
  # Lua code gets a standard error instead, such as
  # `bad argument #1 to 'add' (number expected, got string)`.
  class ConversionError < Error
    @reason : String
    @keys : Array(Value)

    # The type a top-level value was expected to have, for messages about
    # missing arguments.
    protected getter expected : String?

    # Creates an error with *message*.
    def initialize(message : String)
      initialize(message, [] of Value, nil)
    end

    # Creates an error saying that a value of type *expected* was needed
    # where *value* was found, like `number expected, got string`.
    def initialize(*, expected : String, got value : Value)
      initialize("#{expected} expected, got #{Bridge.type_name(value)}", [] of Value, expected)
    end

    protected def initialize(@reason : String, @keys : Array(Value), @expected : String?)
      super(@keys.empty? ? @reason : "#{@reason} at #{ConversionError.path(@keys)}")
      preset_callstack
    end

    # Returns this error as raised for the value under *key* of a table.
    protected def at(key : Value) : ConversionError
      ConversionError.new(@reason, @keys.dup.unshift(key), nil)
    end

    # Returns the Lua expression locating a value through *keys*, like
    # `items[2].name`.
    protected def self.path(keys : Array(Value)) : String
      String.build do |io|
        keys.each_with_index do |key, i|
          if key.is_a?(Str) && key.to_s.matches?(/\A[A-Za-z_][A-Za-z0-9_]*\z/)
            io << '.' unless i == 0
            io << key
          else
            io << '['
            case key
            when Str            then key.inspect(io)
            when Int64, Float64 then io << Numbers.to_s(key)
            else                     io << Bridge.type_name(key)
            end
            io << ']'
          end
        end
      end
    end
  end

  # :nodoc:
  module Bridge
    private NAME_KEY = Str.new("__name")
    private CALL_KEY = Str.new("__call")

    # Returns the type name of *value* for error messages: its `__name`
    # metafield or its Lua type.
    def self.type_name(value : Value) : String
      metatable = value.as?(Table | Userdata).try(&.metatable)
      if metatable && (name = metatable[NAME_KEY]).is_a?(Str)
        name.to_s
      else
        Lua.type_name(value)
      end
    end

    def self.mismatch(expected : String, value : Value) : ConversionError
      ConversionError.new(expected: expected, got: value)
    end

    def self.out_of_range : ConversionError
      ConversionError.new("value out of range")
    end

    # --- Crystal to Lua -------------------------------------------------

    def self.to_integer(value : Int64) : Value
      value
    end

    def self.to_integer(value : Int) : Value
      unless Int64::MIN <= value && value <= Int64::MAX
        raise ConversionError.new("#{value} does not fit in a Lua integer")
      end
      value.to_i64!
    end

    def self.sequence_table(items : Indexable, state : State) : Table
      table = Table.new(items.size, 0)
      items.each_with_index do |item, i|
        value = item.to_lua(state)
        table.set_int(i.to_i64 + 1, value) unless value.nil?
      end
      table
    end

    def self.hash_table(hash : Hash, state : State) : Table
      table = Table.new(0, hash.size)
      hash.each { |key, value| set_field(table, key.to_lua(state), value.to_lua(state)) }
      table
    end

    def self.named_table(tuple : NamedTuple, state : State) : Table
      table = Table.new(0, tuple.size)
      tuple.each { |key, value| table[Str.new(key.to_s)] = value.to_lua(state) }
      table
    end

    private def self.set_field(table : Table, key : Value, value : Value) : Nil
      case key
      when Nil     then raise ConversionError.new("table index is nil")
      when Float64 then raise ConversionError.new("table index is NaN") if key.nan?
      end
      table[key] = value
    end

    # --- Lua to Crystal -------------------------------------------------

    def self.boolean(value : Value) : Bool
      value.is_a?(Bool) ? value : raise mismatch("boolean", value)
    end

    def self.integer(value : Value, type : T.class) : T forall T
      unless i = Numbers.to_integer?(value)
        raise ConversionError.new("number has no integer representation") if Numbers.to_number?(value)
        raise mismatch("number", value)
      end
      {% if T == Int64 %}
        i
      {% else %}
        raise out_of_range unless T::MIN <= i && i <= T::MAX
        T.new!(i)
      {% end %}
    end

    def self.float(value : Value, type : T.class) : T forall T
      f = Numbers.to_float?(value) || raise mismatch("number", value)
      {% if T == Float64 %}
        f
      {% else %}
        raise out_of_range if f.finite? && f.abs > T::MAX
        T.new!(f)
      {% end %}
    end

    def self.string(value : Value) : String
      case value
      when Str            then value.to_s
      when Int64, Float64 then Numbers.to_s(value)
      else                     raise mismatch("string", value)
      end
    end

    def self.bytes(value : Value) : Bytes
      value.is_a?(Str) ? value.to_slice.dup : string(value).to_slice.dup
    end

    def self.char(value : Value) : Char
      string = string(value)
      raise ConversionError.new("string of one character expected") unless string.size == 1
      string[0]
    end

    # Returns *value* if it is a *type*, which is a reference type of `Value`.
    def self.exactly(value : Value, type : T.class, expected : String) : T forall T
      value.as?(T) || raise mismatch(expected, value)
    end

    def self.table(value : Value) : Table
      value.as?(Table) || raise mismatch("table", value)
    end

    def self.callable(value : Value) : Value
      return value if value.is_a?(Function)
      metatable = value.as?(Table | Userdata).try(&.metatable)
      return value if metatable && !metatable[CALL_KEY].nil?
      raise mismatch("function", value)
    end

    # Returns *value* converted to *type*, reporting a failure under *key*.
    def self.convert_at(key : Value, value : Value, state : State, type : T.class) : T forall T
      T.from_lua(value, state)
    rescue ex : ConversionError
      raise ex.at(key)
    end

    def self.position(table : Table, index : Int32, state : State, type : T.class) : T forall T
      key = index.to_i64
      convert_at(key, table.get_int(key), state, T)
    end

    def self.field(table : Table, name : String, state : State, type : T.class) : T forall T
      key = Str.new(name)
      convert_at(key, table.get_str(key), state, T)
    end

    def self.array_of(value : Value, state : State, type : T.class) : Array(T) forall T
      table, size = sequence(value)
      Array(T).new(size) { |i| element(table, i + 1, state, T) }
    end

    def self.deque_of(value : Value, state : State, type : T.class) : Deque(T) forall T
      table, size = sequence(value)
      deque = Deque(T).new(size)
      1.upto(size) { |i| deque << element(table, i, state, T) }
      deque
    end

    def self.slice_of(value : Value, state : State, type : T.class) : Slice(T) forall T
      table, size = sequence(value)
      Slice(T).new(size) { |i| element(table, i + 1, state, T) }
    end

    def self.hash_of(value : Value, state : State, key_type : K.class, value_type : V.class) : Hash(K, V) forall K, V
      table = table(value)
      hash = Hash(K, V).new
      table.each { |key, item| hash[convert_at(key, key, state, K)] = convert_at(key, item, state, V) }
      hash
    end

    # Returns *value* as a table holding a proper sequence, with its length.
    private def self.sequence(value : Value) : {Table, Int32}
      table = table(value)
      size = table.size
      count = 0_i64
      table.each { count += 1 }
      raise not_a_sequence unless count == size && size <= Int32::MAX
      {table, size.to_i32}
    end

    private def self.element(table : Table, index : Int32, state : State, type : T.class) : T forall T
      key = index.to_i64
      value = table.get_int(key)
      raise not_a_sequence if value.nil?
      convert_at(key, value, state, T)
    end

    private def self.not_a_sequence : ConversionError
      ConversionError.new("table is not a sequence")
    end

    # Returns the error for a value that converts to no member of a union,
    # given the failures of the members tried and the Lua type *names* of
    # the members only accepting their own type.
    def self.union_error(value : Value, errors : Array(ConversionError), names : Array(String)) : ConversionError
      errors.find(&.expected.nil?) ||
        mismatch(names.concat(errors.compact_map(&.expected)).uniq!.join(" or "), value)
    end

    # Returns the results of a call, *values*, converted to *type*: a
    # `Tuple` type takes one result per element, any other type the first
    # result.
    def self.results(values : Array(Value), state : State, type : T.class) : T forall T
      {% if T < Tuple %}
        T.new({% for element, i in T.type_vars %} result(values, {{ i }}, state, {{ element }}), {% end %})
      {% else %}
        T.from_lua(values.first?, state)
      {% end %}
    end

    private def self.result(values : Array(Value), index : Int32, state : State, type : T.class) : T forall T
      T.from_lua(values[index]?, state)
    rescue ex : ConversionError
      raise ConversionError.new("bad result ##{index + 1} (#{ex.message})")
    end
  end

  class Str
    # Returns `self`.
    def to_lua(state : State) : Value
      self
    end

    # Returns *value* if it is a string; raises `ConversionError` otherwise.
    def self.from_lua(value : Value, state : State) : Str
      Bridge.exactly(value, Str, "string")
    end
  end

  class Table
    # Returns `self`.
    def to_lua(state : State) : Value
      self
    end

    # Returns *value* if it is a table; raises `ConversionError` otherwise.
    def self.from_lua(value : Value, state : State) : Table
      Bridge.exactly(value, Table, "table")
    end
  end

  abstract class Function
    # Returns `self`.
    def to_lua(state : State) : Value
      self
    end

    # Returns *value* if it is a function; raises `ConversionError`
    # otherwise.
    def self.from_lua(value : Value, state : State) : Function
      Bridge.exactly(value, Function, "function")
    end
  end

  class Userdata
    # Returns `self`.
    def to_lua(state : State) : Value
      self
    end

    # Returns *value* if it is a userdata; raises `ConversionError`
    # otherwise.
    def self.from_lua(value : Value, state : State) : Userdata
      Bridge.exactly(value, Userdata, "userdata")
    end
  end

  class Coroutine
    # Returns `self`.
    def to_lua(state : State) : Value
      self
    end

    # Returns *value* if it is a coroutine; raises `ConversionError`
    # otherwise.
    def self.from_lua(value : Value, state : State) : Coroutine
      Bridge.exactly(value, Coroutine, "thread")
    end
  end
end

struct Nil
  # Returns `nil`.
  def to_lua(state : Lua::State) : Lua::Value
    nil
  end

  # Returns `nil` if *value* is `nil`; raises `Lua::ConversionError`
  # otherwise.
  def self.from_lua(value : Lua::Value, state : Lua::State) : Nil
    value.nil? ? nil : raise Lua::Bridge.mismatch("nil", value)
  end
end

struct Bool
  # Returns `self`.
  def to_lua(state : Lua::State) : Lua::Value
    self
  end

  # Returns *value* if it is a boolean; raises `Lua::ConversionError`
  # otherwise. Other values are not converted by truthiness.
  def self.from_lua(value : Lua::Value, state : Lua::State) : Bool
    Lua::Bridge.boolean(value)
  end
end

struct Int
  # Returns `self` as a Lua integer.
  #
  # Raises `Lua::ConversionError` if the value does not fit in an `Int64`.
  def to_lua(state : Lua::State) : Lua::Value
    Lua::Bridge.to_integer(self)
  end

  # Returns *value* converted to this integer type.
  #
  # Accepts integers, floats with an exact integer value and strings
  # convertible to such numbers, as Lua does for integer arguments. Raises
  # `Lua::ConversionError` for other values and for numbers out of the range
  # of the type.
  def self.from_lua(value : Lua::Value, state : Lua::State) : self
    Lua::Bridge.integer(value, self)
  end
end

struct Float
  # Returns `self` as a Lua float.
  def to_lua(state : Lua::State) : Lua::Value
    to_f64
  end

  # Returns *value* converted to this float type.
  #
  # Accepts numbers and strings convertible to numbers, as Lua does for
  # number arguments. Raises `Lua::ConversionError` for other values and for
  # finite numbers out of the range of the type.
  def self.from_lua(value : Lua::Value, state : Lua::State) : self
    Lua::Bridge.float(value, self)
  end
end

class String
  # Returns `self` as a Lua string.
  def to_lua(state : Lua::State) : Lua::Value
    Lua::Str.new(self)
  end

  # Returns *value* converted to a string.
  #
  # Accepts strings and numbers, which convert as with Lua's `tostring`.
  # Raises `Lua::ConversionError` for other values.
  def self.from_lua(value : Lua::Value, state : Lua::State) : String
    Lua::Bridge.string(value)
  end
end

struct Symbol
  # Returns the name of the symbol as a Lua string.
  def to_lua(state : Lua::State) : Lua::Value
    Lua::Str.new(to_s)
  end
end

struct Char
  # Returns the UTF-8 encoding of the character as a Lua string.
  def to_lua(state : Lua::State) : Lua::Value
    Lua::Str.new(to_s)
  end

  # Returns the only character of the string *value*.
  #
  # Raises `Lua::ConversionError` unless *value* converts to a `String` of
  # exactly one character.
  def self.from_lua(value : Lua::Value, state : Lua::State) : Char
    Lua::Bridge.char(value)
  end
end

module Indexable(T)
  # Returns a new Lua table holding the elements, converted with `to_lua`,
  # as the sequence `1..size`.
  def to_lua(state : Lua::State) : Lua::Value
    Lua::Bridge.sequence_table(self, state)
  end
end

struct Slice(T)
  # Returns a Lua string holding a copy of the bytes for `Bytes`, and a new
  # sequence table for other slices.
  def to_lua(state : Lua::State) : Lua::Value
    {% if T == UInt8 %}
      Lua::Str.new(self)
    {% else %}
      super
    {% end %}
  end

  # Returns a new slice converted from *value*.
  #
  # `Bytes` take a copy of the bytes of a string (or of a number converted
  # to a string); other slices take the elements of a sequence table.
  # Raises `Lua::ConversionError` for other values.
  def self.from_lua(value : Lua::Value, state : Lua::State) : self
    {% if T == UInt8 %}
      Lua::Bridge.bytes(value)
    {% else %}
      Lua::Bridge.slice_of(value, state, T)
    {% end %}
  end
end

class Array(T)
  # Returns a new array holding the elements of the sequence table *value*,
  # each converted with `T.from_lua`.
  #
  # Raises `Lua::ConversionError` unless *value* is a table whose keys are
  # exactly `1..n` and whose elements all convert.
  def self.from_lua(value : Lua::Value, state : Lua::State) : self
    Lua::Bridge.array_of(value, state, T)
  end
end

class Deque(T)
  # Returns a new deque holding the elements of the sequence table *value*,
  # each converted with `T.from_lua`.
  #
  # Raises `Lua::ConversionError` unless *value* is a table whose keys are
  # exactly `1..n` and whose elements all convert.
  def self.from_lua(value : Lua::Value, state : Lua::State) : self
    Lua::Bridge.deque_of(value, state, T)
  end
end

struct Tuple
  # Returns a tuple holding the values at indices `1..size` of the table
  # *value*, each converted to the type of its element.
  #
  # Other keys of the table are ignored. Raises `Lua::ConversionError` if
  # *value* is not a table or an element does not convert.
  def self.from_lua(value : Lua::Value, state : Lua::State) : self
    {% begin %}
      table = Lua::Bridge.table(value)
      Tuple.new({% for i in 0...T.size %} Lua::Bridge.position(table, {{ i + 1 }}, state, {{ T[i] }}), {% end %})
    {% end %}
  end
end

struct NamedTuple
  # Returns a new Lua table holding the values, converted with `to_lua`,
  # under the names of their keys.
  def to_lua(state : Lua::State) : Lua::Value
    Lua::Bridge.named_table(self, state)
  end

  # Returns a named tuple holding the fields of the table *value* named
  # after its keys, each converted to the type of its value.
  #
  # Other keys of the table are ignored. Raises `Lua::ConversionError` if
  # *value* is not a table or a field does not convert.
  def self.from_lua(value : Lua::Value, state : Lua::State) : self
    {% begin %}
      table = Lua::Bridge.table(value)
      NamedTuple.new({% for key, type in T %} {{ key.stringify }}: Lua::Bridge.field(table, {{ key.stringify }}, state, {{ type }}), {% end %})
    {% end %}
  end
end

class Hash(K, V)
  # Returns a new Lua table holding the entries, with keys and values
  # converted with `to_lua`.
  #
  # Raises `Lua::ConversionError` if a key converts to `nil` or NaN.
  def to_lua(state : Lua::State) : Lua::Value
    Lua::Bridge.hash_table(self, state)
  end

  # Returns a new hash holding the entries of the table *value*, with keys
  # converted with `K.from_lua` and values with `V.from_lua`.
  #
  # Raises `Lua::ConversionError` if *value* is not a table or an entry does
  # not convert.
  def self.from_lua(value : Lua::Value, state : Lua::State) : self
    Lua::Bridge.hash_of(value, state, K, V)
  end
end

# Returns *value* converted to a member type of the union.
#
# A member that is exactly the type of *value* wins (`String` counts as
# exact for a Lua string); then, for numbers, integer members for integers
# and float members for floats; then the other members in order; then, for
# strings, the numeric members. Raises `Lua::ConversionError` if no member
# accepts *value*.
def Union.from_lua(value : Lua::Value, state : Lua::State)
  {% begin %}
    {% strict = [Nil, Bool, Lua::Str, Lua::Table, Lua::Function, Lua::Userdata, Lua::Coroutine] %}
    {% exact = T.select { |type| strict.includes?(type) || type == Int64 || type == Float64 || type == String } %}
    {% ints = T.select { |type| type < Int } %}
    {% floats = T.select { |type| type < Float } %}
    {% others = T.reject { |type| strict.includes?(type) || type < Int || type < Float } %}
    {% lua_names = {"Bool" => "boolean", "Lua::Str" => "string", "Lua::Table" => "table", "Lua::Function" => "function", "Lua::Userdata" => "userdata", "Lua::Coroutine" => "thread"} %}
    {% names = T.select { |type| strict.includes?(type) && type != Nil }.map { |type| lua_names[type.stringify] } %}
    {% unless exact.empty? %}
      case value
      {% for type in exact %}
        {% if type == String %}
          when Lua::Str then return value.to_s
        {% else %}
          when {{ type }} then return value
        {% end %}
      {% end %}
      end
    {% end %}
    errors = [] of Lua::ConversionError
    {% for pair in [{Int64, ints + floats + others}, {Float64, floats + ints + others}, {Lua::Str, others + ints + floats}] %}
      {% unless pair[1].empty? %}
        if value.is_a?({{ pair[0] }})
          {% for type in pair[1] %}
            begin
              return {{ type }}.from_lua(value, state)
            rescue ex : Lua::ConversionError
              errors << ex
            end
          {% end %}
        end
      {% end %}
    {% end %}
    {% unless (others + ints + floats).empty? %}
      unless value.is_a?(Int64 | Float64 | Lua::Str)
        {% for type in others + ints + floats %}
          begin
            return {{ type }}.from_lua(value, state)
          rescue ex : Lua::ConversionError
            errors << ex
          end
        {% end %}
      end
    {% end %}
    raise Lua::Bridge.union_error(value, errors, [{% for name in names %} {{ name }}, {% end %}] of String)
  {% end %}
end
