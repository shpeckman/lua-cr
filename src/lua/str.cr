module Lua
  # Seed mixed into every string hash; shared by all states so strings can
  # move freely between them.
  private SEED = Random::Secure.rand(UInt32)

  # Strings up to this many bytes are "short" in Lua's sense.
  private MAX_SHORT_LEN = 40

  # An immutable Lua string: a sequence of bytes, not necessarily UTF-8.
  class Str
    include Comparable(Str)

    @bytes : Bytes
    @hash : UInt32 = 0_u32
    @hashed : Bool = false

    # Returns a Lua string holding the bytes of *string*.
    def self.new(string : String) : Str
      new(string.to_slice, copy: false)
    end

    # Returns a Lua string holding *bytes*.
    #
    # Unless *copy* is `false`, the bytes are copied; with `copy: false` the
    # caller must never modify *bytes* afterwards.
    def initialize(bytes : Bytes, copy : Bool = true)
      if copy
        source = Str.buffer(bytes.size)
        source.copy_from(bytes)
      else
        source = bytes
      end
      @bytes = Slice.new(source.to_unsafe, source.size, read_only: true)
    end

    # Returns *size* bytes of uninitialized memory for a new string: the
    # caller fills every byte before passing them to `Str.new` with
    # `copy: false`. `Bytes.new` would clear them first.
    protected def self.buffer(size : Int32) : Bytes
      Bytes.new(GC.malloc_atomic(size).as(UInt8*), size)
    end

    # Returns the number of bytes in the string.
    def bytesize : Int32
      @bytes.size
    end

    # Returns the bytes of the string, as a read-only slice.
    def to_slice : Bytes
      @bytes
    end

    # Returns the string as a Crystal `String`; invalid UTF-8 is kept as is.
    def to_s : String
      String.new(@bytes)
    end

    def to_s(io : IO) : Nil
      io.write(@bytes)
    end

    def inspect(io : IO) : Nil
      to_s.inspect(io)
    end

    def ==(other : Str) : Bool
      return true if same?(other)
      return false unless @bytes.size == other.bytesize
      return false if lua_hash != other.lua_hash
      @bytes == other.to_slice
    end

    def ==(other : String) : Bool
      @bytes == other.to_slice
    end

    # Compares bytewise, as Lua does in the "C" locale.
    def <=>(other : Str) : Int32
      @bytes <=> other.to_slice
    end

    def hash(hasher)
      hasher.bytes(@bytes)
    end

    protected def short? : Bool
      @bytes.size <= MAX_SHORT_LEN
    end

    # Lua's string hash ('luaS_hash'), computed once.
    protected def lua_hash : UInt32
      return @hash if @hashed
      h = SEED ^ @bytes.size.to_u32!
      i = @bytes.size
      while i > 0
        i -= 1
        h ^= (h << 5) &+ (h >> 2) &+ @bytes.unsafe_fetch(i)
      end
      @hashed = true
      @hash = h
    end
  end
end
