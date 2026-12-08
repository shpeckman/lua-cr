module Lua
  # A Lua table: an associative array with an array part for integer keys
  # 1..n and a hash part for everything else (port of ltable.c).
  #
  # Indexing through `#[]` and `#[]=` is raw: metamethods are not called.
  class Table
    # A slot of the hash part. A `nil` key marks a free slot; a key with a
    # `nil` value is a removed entry that `next` can still traverse.
    private struct Node
      property key : Value = nil
      property val : Value = nil
      property next : Int32 = 0
    end

    # Log2 of the largest array part.
    private MAXABITS = 31
    private MAXASIZE = 1_u32 << MAXABITS
    # Log2 of the largest hash part.
    private MAXHBITS = MAXABITS - 1

    # Shared empty hash part of tables without hash entries; never written.
    private DUMMY = Pointer(Node).malloc(1)

    # Bytes per array slot: payload and tag.
    private SLOT_SIZE = sizeof(UInt64) + sizeof(UInt8)

    # Tags of array slots; an empty slot holds `nil`. A reference slot
    # holds the object address, other slots the raw bits of the value.
    private TAG_EMPTY = 0_u8
    private TAG_BOOL  = 1_u8
    private TAG_INT   = 2_u8
    private TAG_FLOAT = 3_u8
    private TAG_REF   = 4_u8

    # Ivar order matters: the first fills the padding after the type id and
    # the small ones come last, so that a table takes 56 bytes. The
    # collector adds a byte to each object and rounds up to 16, so 64 bytes
    # would take 80.

    # Every node at or above this index has a key ('lastfree').
    @lastfree : Int32 = 0
    @nodes : Pointer(Node) = DUMMY
    # Array part ('compact array'): *asize* 8-byte payloads followed by
    # *asize* tag bytes, in one block the GC scans for references.
    @array : Pointer(UInt64) = Pointer(UInt64).null

    # Returns the metatable of the table, or `nil`.
    getter metatable : Table?

    @asize : UInt32 = 0_u32
    @lenhint : UInt32 = 0_u32
    @lsizenode : UInt8 = 0_u8
    @dummy : Bool = true

    # Cache of absent metamethods when this table is a metatable: bit *e* set
    # means the metamethod with event number *e* is known to be absent.
    protected property tm_flags : UInt8 = TM_CACHE_MASK

    # Sets the metatable of the table (`nil` removes it), without checking a
    # `__metatable` field.
    def metatable=(@metatable : Table?) : Table?
    end

    # Creates a table with room for *narray* sequence entries and *nhash*
    # other entries.
    #
    # Raises `ArgumentError` when a size is negative.
    def initialize(narray : Int = 0, nhash : Int = 0)
      raise ArgumentError.new("Negative table size") if narray < 0 || nhash < 0
      resize(narray.to_u32, nhash.to_u32) if narray > 0 || nhash > 0
    end

    # Returns the value stored under *key*, or `nil`.
    def [](key : Value) : Value
      get(key)
    end

    # Stores *value* under *key*; a `nil` *value* removes the entry.
    #
    # Raises `ArgumentError` when *key* is `nil` or NaN.
    def []=(key : Value, value : Value) : Value
      case key
      when Nil     then raise ArgumentError.new("table index is nil")
      when Float64 then raise ArgumentError.new("table index is NaN") if key.nan?
      end
      set(key, value)
      value
    end

    # Returns the border of the table: the length operator `#` without the
    # `__len` metamethod.
    def size : Int64
      length.to_i64!
    end

    # Yields each key and value of the table, in `next` order.
    #
    # Assigning `nil` to existing fields during the iteration is allowed;
    # adding new keys is not.
    def each(& : Value, Value ->) : Nil
      i = 0_u32
      while i < @asize
        yield (i + 1).to_i64, arr_get(i) unless arr_empty?(i)
        i += 1
      end
      j = 0
      while j < node_count
        n = @nodes[j]
        yield n.key, n.val unless n.val.nil?
        j += 1
      end
    end

    def inspect(io : IO) : Nil
      io << "table: 0x"
      object_id.to_s(io, 16)
    end

    def to_s(io : IO) : Nil
      inspect(io)
    end

    # --- Raw access for the VM and libraries ------------------------------

    # Returns the raw value of *key* ('luaH_get').
    protected def get(key : Value) : Value
      case key
      when Int64 then get_int(key)
      when Str   then get_str(key)
      when Nil   then nil
      when Float64
        if i = Numbers.float_to_int?(key)
          get_int(i)
        else
          get_generic(key)
        end
      else
        get_generic(key)
      end
    end

    # Returns the raw value of integer *key* ('luaH_getint').
    @[AlwaysInline]
    protected def get_int(key : Int64) : Value
      u = key.to_u64! &- 1_u64
      if u < @asize
        arr_get(u)
      else
        get_int_from_hash(key)
      end
    end

    # Returns the raw value of string *key* ('luaH_getstr').
    protected def get_str(key : Str) : Value
      i = (key.lua_hash & (node_count - 1)).to_i32!
      loop do
        n = @nodes + i
        k = n.value.key
        return n.value.val if k.is_a?(Str) && k == key
        nx = n.value.next
        return if nx == 0
        i += nx
      end
    end

    # Overwrites the value of *key* when its current value is not `nil`, or
    # when it is an empty array slot and the metatable has no `__newindex`;
    # returns whether it did ('luaH_fastseti').
    protected def replace?(key : Value, value : Value) : Bool
      case key
      when Int64 then replace_int?(key, value)
      when Str   then replace_slot?(find_str(key), value)
      when Nil   then false
      when Float64
        if i = Numbers.float_to_int?(key)
          replace_int?(i, value)
        else
          replace_slot?(find_generic(key), value)
        end
      else
        replace_slot?(find_generic(key), value)
      end
    end

    # :ditto:
    @[AlwaysInline]
    protected def replace_int?(key : Int64, value : Value) : Bool
      u = key.to_u64! &- 1_u64
      if u < @asize
        return false if arr_empty?(u) && !no_newindex?
        arr_set(u, value)
        true
      else
        replace_slot?(find_int(key), value)
      end
    end

    # Whether the metatable is known to have no `__newindex`, so a store
    # may fill an empty slot ('checknoTM').
    @[AlwaysInline]
    private def no_newindex? : Bool
      mt = @metatable
      mt.nil? || mt.tm_flags & (1_u8 << TM::NEWINDEX.value) != 0
    end

    # Sets the raw value of *key*; *key* must not be `nil` or NaN
    # ('luaH_set').
    protected def set(key : Value, value : Value) : Nil
      if key.is_a?(Float64) && (i = Numbers.float_to_int?(key))
        set_int(i, value)
        return
      end
      return set_int(key, value) if key.is_a?(Int64)
      if key.is_a?(Str)
        slot = find_str(key)
        @tm_flags = 0_u8
      else
        slot = find_generic(key)
      end
      if slot >= 0
        (@nodes + slot).value.val = value
      else
        new_key(key, value)
      end
    end

    # Sets the raw value of integer *key* ('luaH_setint').
    protected def set_int(key : Int64, value : Value) : Nil
      u = key.to_u64! &- 1_u64
      if u < @asize
        arr_set(u, value)
      elsif (slot = find_int(key)) >= 0
        (@nodes + slot).value.val = value
      else
        new_key(key, value)
      end
    end

    # Returns the size of the array part.
    @[AlwaysInline]
    protected def array_size : UInt32
      @asize
    end

    # Returns the border of the table ('luaH_getn').
    protected def length : UInt64
      asize = @asize
      if asize > 0
        limit = @lenhint
        limit = 1_u32 if limit == 0
        if arr_empty?(limit - 1)
          4.times do
            break unless limit > 1
            limit -= 1
            return new_hint(limit) unless arr_empty?(limit - 1)
          end
          return new_hint(bin_search(0_u32, limit))
        else
          4.times do
            break unless limit < asize
            limit += 1
            return new_hint(limit - 1) if arr_empty?(limit - 1)
          end
          return new_hint(bin_search(limit, asize)) if arr_empty?(asize - 1)
        end
        @lenhint = asize
      end
      if @dummy || get_int_from_hash((asize.to_u64 + 1).to_i64!).nil?
        asize.to_u64
      else
        hash_search(asize)
      end
    end

    # Returns the entry after *key* in traversal order, or `nil` at the end
    # ('luaH_next').
    protected def next(key : Value) : {Value, Value}?
      i = find_index(key)
      while i < @asize
        return {(i + 1).to_i64, arr_get(i)} unless arr_empty?(i)
        i += 1
      end
      j = (i - @asize).to_i32
      while j < node_count
        n = @nodes[j]
        return {n.key, n.val} unless n.val.nil?
        j += 1
      end
      nil
    end

    # Resizes the array part to *nasize* entries and the hash part to hold
    # *nhsize* entries ('luaH_resize').
    protected def resize(nasize : UInt32, nhsize : UInt32) : Nil
      raise RuntimeError.new(Str.new("table overflow")) if nasize > MAXASIZE
      old_asize = @asize
      old_nodes, old_count, old_dummy = @nodes, node_count, @dummy
      alloc_nodes(nhsize)
      i = nasize
      while i < old_asize
        insert_key((i + 1).to_i64, arr_get(i)) unless arr_empty?(i)
        i += 1
      end
      if nasize != old_asize
        if nasize > 0
          array = GC.malloc(LibC::SizeT.new(nasize) * SLOT_SIZE).as(UInt64*)
          if (kept = Math.min(old_asize, nasize)) > 0
            array.copy_from(@array, kept)
            (array + nasize).as(UInt8*).copy_from(arr_tags, kept)
          end
        else
          array = Pointer(UInt64).null
        end
        @array = array
      end
      @asize = nasize
      @lenhint = nasize // 2
      unless old_dummy
        old_count.times do |j|
          n = old_nodes[j]
          set_checked(n.key, n.val) unless n.val.nil?
        end
      end
    end

    # Resizes the array part to *nasize*, keeping the hash part size.
    protected def resize_array(nasize : UInt32) : Nil
      resize(nasize, @dummy ? 0_u32 : node_count.to_u32)
    end

    # --- Array part -------------------------------------------------------

    @[AlwaysInline]
    private def arr_tags : Pointer(UInt8)
      (@array + @asize).as(UInt8*)
    end

    @[AlwaysInline]
    private def arr_empty?(k) : Bool
      arr_tags[k] == TAG_EMPTY
    end

    # 'getArrTag' and 'getArrVal'. Rebuilds the `Value` union in place: its
    # type id comes from the tag, or from the object header of a reference.
    @[AlwaysInline]
    private def arr_get(k) : Value
      bits = @array[k]
      type_id = case arr_tags[k]
                when TAG_REF   then Pointer(Int32).new(bits).value
                when TAG_INT   then Int64.crystal_instance_type_id
                when TAG_FLOAT then Float64.crystal_instance_type_id
                when TAG_BOOL  then Bool.crystal_instance_type_id
                else                Nil.crystal_instance_type_id
                end
      value = uninitialized Value
      pointerof(value).as(Int32*).value = type_id
      (pointerof(value).as(UInt64*) + 1).value = bits
      value
    end

    @[AlwaysInline]
    private def arr_set(k, value : Value) : Nil
      tag, bits = case value
                  in Nil       then {TAG_EMPTY, 0_u64}
                  in Bool      then {TAG_BOOL, value ? 1_u64 : 0_u64}
                  in Int64     then {TAG_INT, value.unsafe_as(UInt64)}
                  in Float64   then {TAG_FLOAT, value.unsafe_as(UInt64)}
                  in Reference then {TAG_REF, value.object_id}
                  end
      @array[k] = bits
      arr_tags[k] = tag
    end

    # --- Hash part --------------------------------------------------------

    @[AlwaysInline]
    private def node_count : Int32
      1 << @lsizenode
    end

    # Returns the bytes of the parts of a table with *narray* array slots
    # and room for *nhash* hash entries. A hash part too large to create
    # counts as empty, so that `.new` reports the overflow.
    protected def self.byte_size(narray : Int, nhash : Int) : Int64
      lsize = nhash > 0 ? Numbers.ceil_log2(nhash.to_u32) : 0
      nodes = nhash > 0 && lsize <= MAXHBITS ? 1_i64 << lsize : 0_i64
      instance_sizeof(Table).to_i64 + narray.to_i64 * SLOT_SIZE + nodes * sizeof(Node)
    end

    # 'setnodevector'
    private def alloc_nodes(size : UInt32) : Nil
      if size == 0
        @nodes = DUMMY
        @lsizenode = 0_u8
        @dummy = true
        @lastfree = 0
      else
        lsize = Numbers.ceil_log2(size)
        raise RuntimeError.new(Str.new("table overflow")) if lsize > MAXHBITS
        @nodes = Pointer(Node).malloc(1 << lsize)
        @lsizenode = lsize.to_u8
        @dummy = false
        @lastfree = 1 << lsize
      end
    end

    # 'hashmod'
    @[AlwaysInline]
    private def hash_mod(n : UInt64) : Int32
      (n % ((node_count - 1) | 1).to_u64).to_i32!
    end

    # 'hashint'
    @[AlwaysInline]
    private def hash_int(i : Int64) : Int32
      ui = i.to_u64!
      if ui <= Int32::MAX.to_u64
        ui.to_i32! % ((node_count - 1) | 1)
      else
        hash_mod(ui)
      end
    end

    # 'l_hashfloat'
    protected def self.hash_float(n : Float64) : UInt32
      frac, exp = Math.frexp(n)
      m = frac * 2147483648.0
      return 0_u32 unless m >= -9223372036854775808.0 && m < 9223372036854775808.0
      u = exp.to_u32! &+ m.to_i64!.to_u32!
      u <= Int32::MAX.to_u32 ? u : ~u
    end

    # 'mainpositionTV'
    private def main_position(key : Value) : Int32
      case key
      when Int64   then hash_int(key)
      when Str     then (key.lua_hash & (node_count - 1)).to_i32!
      when Float64 then hash_mod(Table.hash_float(key).to_u64)
      when Bool    then key ? (1 & (node_count - 1)) : 0
      when Reference
        hash_mod(key.object_id.to_u32!.to_u64)
      else
        0
      end
    end

    # 'equalkey'
    @[AlwaysInline]
    private def key_equal?(a : Value, b : Value) : Bool
      case a
      when Str     then b.is_a?(Str) && a == b
      when Int64   then b.is_a?(Int64) && a == b
      when Float64 then b.is_a?(Float64) && a == b
      when Bool    then b.is_a?(Bool) && a == b
      when Nil     then false
      when Reference
        b.is_a?(Reference) && a.same?(b)
      else
        false
      end
    end

    # Returns the node index holding *key*, or -1 ('getgeneric').
    private def find_generic(key : Value) : Int32
      i = main_position(key)
      loop do
        n = @nodes + i
        return i if key_equal?(key, n.value.key)
        nx = n.value.next
        return -1 if nx == 0
        i += nx
      end
    end

    private def find_str(key : Str) : Int32
      i = (key.lua_hash & (node_count - 1)).to_i32!
      loop do
        n = @nodes + i
        k = n.value.key
        return i if k.is_a?(Str) && k == key
        nx = n.value.next
        return -1 if nx == 0
        i += nx
      end
    end

    # 'getintfromhash'
    private def find_int(key : Int64) : Int32
      i = hash_int(key)
      loop do
        n = @nodes + i
        k = n.value.key
        return i if k.is_a?(Int64) && k == key
        nx = n.value.next
        return -1 if nx == 0
        i += nx
      end
    end

    private def get_int_from_hash(key : Int64) : Value
      slot = find_int(key)
      slot < 0 ? nil : @nodes[slot].val
    end

    private def get_generic(key : Value) : Value
      slot = find_generic(key)
      slot < 0 ? nil : @nodes[slot].val
    end

    @[AlwaysInline]
    private def replace_slot?(slot : Int32, value : Value) : Bool
      return false if slot < 0
      n = @nodes + slot
      return false if n.value.val.nil?
      n.value.val = value
      true
    end

    # 'getfreepos'
    private def free_position : Int32
      while @lastfree > 0
        @lastfree -= 1
        return @lastfree if @nodes[@lastfree].key.nil?
      end
      -1
    end

    # Inserts a key known to be absent; returns `false` when the hash part
    # is full ('insertkey').
    private def insert_key(key : Value, value : Value) : Bool
      mp = main_position(key)
      if !@nodes[mp].val.nil? || @dummy
        f = free_position
        return false if f < 0
        othern = main_position(@nodes[mp].key)
        if othern != mp
          while othern + @nodes[othern].next != mp
            othern += @nodes[othern].next
          end
          (@nodes + othern).value.next = f - othern
          (@nodes + f).value = @nodes[mp]
          if @nodes[mp].next != 0
            (@nodes + f).value.next = @nodes[f].next + mp - f
            (@nodes + mp).value.next = 0
          end
          (@nodes + mp).value.val = nil
        else
          if @nodes[mp].next != 0
            (@nodes + f).value.next = mp + @nodes[mp].next - f
          end
          (@nodes + mp).value.next = f - mp
          mp = f
        end
      end
      n = @nodes + mp
      n.value.key = key
      n.value.val = value
      true
    end

    # 'newcheckedkey'
    private def set_checked(key : Value, value : Value) : Nil
      if key.is_a?(Int64) && (key.to_u64! &- 1_u64) < @asize
        arr_set(key - 1, value)
      else
        insert_key(key, value)
      end
    end

    # 'luaH_newkey'
    private def new_key(key : Value, value : Value) : Nil
      return if value.nil?
      unless insert_key(key, value)
        if append?(key)
          # Filling a list: doubling the array part spares the key count of
          # a rehash.
          resize(@asize == 0 ? 4_u32 : @asize * 2, @dummy ? 0_u32 : node_count.to_u32)
        else
          rehash(key)
        end
        set_checked(key, value)
      end
    end

    # Whether *key* extends a full array part by one.
    @[AlwaysInline]
    private def append?(key : Value) : Bool
      asize = @asize
      key.is_a?(Int64) && key == asize.to_i64 + 1 && asize < MAXASIZE // 2 &&
        (asize == 0 || !arr_empty?(asize - 1))
    end

    # --- Rehash -----------------------------------------------------------

    # Key counts of a rehash; a struct on the stack of `#rehash`, passed
    # by value and returned by the counting helpers.
    private struct Counters
      property total : UInt32 = 0_u32
      property na : UInt32 = 0_u32
      property? deleted : Bool = false
      @nums = StaticArray(UInt32, 32).new(0_u32)

      def [](lg : Int32) : UInt32
        @nums[lg]
      end

      def add(lg : Int32, n : UInt32) : Nil
        @nums[lg] += n
      end

      # 'countint'
      def count_int(key : Int64) : Nil
        k = key.to_u64! &- 1_u64
        return unless k < MAXASIZE
        add(Numbers.ceil_log2((k + 1).to_u32!), 1_u32)
        @na += 1
      end
    end

    # 'rehash'
    private def rehash(extra_key : Value) : Nil
      ct = Counters.new
      ct.total = 1_u32
      ct.count_int(extra_key) if extra_key.is_a?(Int64)
      ct = num_use_hash(ct)
      if ct.na == 0
        asize = @asize
      else
        ct = num_use_array(ct)
        asize, ct.na = compute_sizes(ct)
      end
      nsize = ct.total - ct.na
      nsize += nsize >> 2 if ct.deleted?
      resize(asize, nsize)
    end

    # 'numusehash'
    private def num_use_hash(ct : Counters) : Counters
      if @dummy
        ct.deleted = true
        return ct
      end
      total = 0_u32
      node_count.times do |i|
        n = @nodes[i]
        if n.val.nil?
          ct.deleted = true
        else
          total += 1
          k = n.key
          ct.count_int(k) if k.is_a?(Int64)
        end
      end
      ct.total += total
      ct
    end

    # 'numusearray'
    private def num_use_array(ct : Counters) : Counters
      ause = 0_u32
      i = 1_u32
      asize = @asize
      ttlg = 1_u32
      (MAXABITS + 1).times do |lg|
        lc = 0_u32
        lim = ttlg
        if lim > asize
          lim = asize
          break if i > lim
        end
        while i <= lim
          lc += 1 unless arr_empty?(i - 1)
          i += 1
        end
        ct.add(lg, lc)
        ause += lc
        ttlg &*= 2
      end
      ct.total += ause
      ct.na += ause
      ct
    end

    # Returns the optimal array size and the number of keys going to the
    # array part ('computesizes').
    private def compute_sizes(ct : Counters) : {UInt32, UInt32}
      a = 0_u32
      na = 0_u32
      optimal = 0_u32
      twotoi = 1_u32
      i = 0
      while twotoi > 0 && twotoi.to_u64 <= ct.na.to_u64 * 3
        nums = ct[i]
        a += nums
        if nums > 0 && twotoi.to_u64 <= a.to_u64 * 3
          optimal = twotoi
          na = a
        end
        i += 1
        twotoi &*= 2
      end
      {optimal, na}
    end

    # --- Length and traversal ---------------------------------------------

    private def new_hint(hint : UInt32) : UInt64
      @lenhint = hint
      hint.to_u64
    end

    # 'binsearch'
    private def bin_search(i : UInt32, j : UInt32) : UInt32
      while j - i > 1
        m = (i + j) // 2
        if arr_empty?(m - 1)
          j = m
        else
          i = m
        end
      end
      i
    end

    # 'hash_search'
    private def hash_search(asize : UInt32) : UInt64
      max = Int64::MAX.to_u64
      i = asize.to_u64 + 1
      rnd = SEED
      n = asize > 0 ? Numbers.ceil_log2(asize) : 0
      mask = (1_u32 << n) &- 1
      incr = (rnd & mask).to_u64 + 1
      j = incr <= max - i ? i + incr : i + 1
      rnd >>= n
      until hash_int_empty?(j)
        i = j
        if j <= max // 2 - 1
          j = j * 2 + (rnd & 1)
          rnd >>= 1
        else
          j = max
          break if hash_int_empty?(j)
          return j
        end
      end
      while j - i > 1
        m = (i + j) // 2
        if hash_int_empty?(m)
          j = m
        else
          i = m
        end
      end
      i
    end

    private def hash_int_empty?(key : UInt64) : Bool
      get_int_from_hash(key.to_i64!).nil?
    end

    # 'findindex'
    private def find_index(key : Value) : UInt32
      return 0_u32 if key.nil?
      if key.is_a?(Int64) && (key.to_u64! &- 1_u64) < @asize
        return key.to_u32!
      end
      slot = find_generic(key)
      raise RuntimeError.new(Str.new("invalid key to 'next'")) if slot < 0
      slot.to_u32 + 1 + @asize
    end
  end
end
