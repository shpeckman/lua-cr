=========
Embedding
=========

Crystal values convert to Lua with ``#to_lua(state)`` and back with
``.from_lua(value, state)``, in the style of ``JSON::Serializable``. The
state API uses them:

.. code-block:: crystal

   lua = Lua::State.new
   lua["limit"] = 10                                   # any Crystal value
   lua["add"] = ->(a : Int64, b : Int64) { a + b }      # a proc becomes a function
   lua.eval("return add(limit, 1)", as: Int32)          # => 11
   lua.eval("return 'a', 2", as: Tuple(String, Int64))  # => {"a", 2}
   lua["limit", as: Float64]                            # => 10.0
   lua.call(lua["add"], 1, 2, as: Int64)                # => 3

``as: Tuple(...)`` takes one result per element (missing results are
``nil``; a bad one raises ``bad result #2 (...)``); any other type takes the
first result. Write ``Tuple(Int64, String)``, not ``{Int64, String}``.

.. contents::
   :local:

Crystal to Lua
--------------

.. list-table::
   :header-rows: 1

   * - Crystal
     - Lua
   * - ``Nil``, ``Bool``
     - ``nil``, boolean
   * - ``Int8``..``Int128``, ``UInt8``..``UInt128``
     - integer
   * - ``Float32``, ``Float64``
     - float
   * - ``String``, ``Char``, ``Bytes``, ``Symbol``
     - string
   * - ``Array``, ``Deque``, ``Tuple``, any ``Indexable``
     - sequence ``{v1, v2, ...}``; ``nil`` elements leave holes
   * - ``Hash``, ``NamedTuple``
     - table
   * - ``Proc``
     - function (see `Functions`_)
   * - ``@[Lua::Expose]`` classes
     - userdata (see `Exposing classes <exposing.rst>`_)
   * - ``Lua::Value`` members
     - themselves

Integers that do not fit in an ``Int64`` (``UInt64::MAX``) raise
``... does not fit in a Lua integer``; hash keys that are ``nil`` or NaN
raise too.

Lua to Crystal
--------------

The rules are Lua's own:

- Integers convert to any integer type if in range (``value out of range``
  otherwise); floats with an exact integer value convert too (``3.0``),
  others fail with ``number has no integer representation``.
- Strings convert to numbers as in arithmetic (``"10"``, ``"0x10"``,
  ``" 1.5 "``), and numbers to ``String`` as ``tostring`` does. ``Bool`` and
  ``Nil`` are strict: no truthiness. ``Char`` needs a one-byte string.
- ``Array(T)`` and ``Deque(T)`` need a proper sequence: keys ``1..n`` and
  nothing else (``table is not a sequence``). ``Tuple(...)`` reads keys
  ``1..n``; ``NamedTuple(...)`` reads its keys (missing ones are ``nil``);
  ``Hash(K, V)`` converts every entry. Tuples ignore extra keys.
- A union (``Int32?``, ``Int32 | String``) converts to the member that
  matches the Lua type exactly (``String`` for a string, ``Int64`` for an
  integer, ...). Otherwise it takes the first member that accepts the
  value: an integer tries the integer members first, a float the float
  members, and a string the numeric members last.
- ``Proc(*T, R)`` wraps a Lua function or a table with ``__call``; calling
  it converts the arguments with ``to_lua`` and the results to ``R`` (a
  ``Tuple`` for several results). Errors in the call raise
  ``Lua::RuntimeError``.
- An exposed class converts back to the wrapped object, subclasses
  included.
- ``Symbol``, ``Set`` and structs other than those above have no
  ``from_lua``.

Failures raise ``Lua::ConversionError`` naming the expected type, the actual
Lua type (or its ``__name``) and where in nested data:

.. code-block:: crystal

   lua.eval("return {1, 'x'}", as: Array(Int32))
   # raises Lua::ConversionError: number expected, got string at [2]

Your own types
--------------

A type takes part by defining both methods; raising
``Lua::ConversionError`` from ``from_lua`` gives the standard error
messages:

.. code-block:: crystal

   record Money, cents : Int64 do
     def to_lua(state : Lua::State) : Lua::Value
       cents.to_lua(state)
     end

     def self.from_lua(value : Lua::Value, state : Lua::State) : self
       new(Int64.from_lua(value, state))
     end
   end

Functions
---------

A proc becomes a Lua function that converts its arguments to the parameter
types:

.. code-block:: crystal

   lua["divmod"] = ->(a : Int64, b : Int64) { {a // b, a % b} }
   lua.eval("return divmod(7, 2)", as: Tuple(Int64, Int64)) # => {3, 1}
   lua.eval("divmod(7, 'x')")
   # raises Lua::RuntimeError: [string "divmod(7, 'x')"]:1: bad argument #2 to 'divmod' (number expected, got string)

- A ``Nil`` result returns nothing, a ``Tuple`` several values, anything
  else one value.
- Missing arguments are ``nil``, so they fail unless the parameter is
  nilable (``bad argument #2 to 'add' (number expected, got no value)``);
  extra arguments are ignored. A ``Lua::Value`` parameter takes any value,
  and a ``Proc`` parameter takes a Lua function.
- Bad arguments raise the standard ``bad argument #n to 'name' (...)`` Lua
  error, which ``pcall`` catches.
- An exception raised by the proc becomes a Lua error whose value is the
  exception message (no position), which ``pcall`` catches. Uncaught, it
  reaches the host as a ``Lua::RuntimeError`` whose ``#cause`` is the
  exception.
- A proc may call Lua back with ``State#call`` or ``#eval``. As ``lua_call``
  does in C, the call runs in the coroutine that called the proc, under
  the limits of the running call, and its errors pass through: Lua's
  message handler and ``__close`` methods have run when the proc sees the
  ``Lua::RuntimeError``. Lua code cannot yield across the proc.
