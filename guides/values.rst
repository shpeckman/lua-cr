======
Values
======

``Lua::Value`` is the union of every Lua value:

.. list-table::
   :header-rows: 1

   * - Lua type
     - Crystal type
   * - ``nil``
     - ``Nil``
   * - ``boolean``
     - ``Bool``
   * - ``number``
     - ``Int64`` (integer), ``Float64``
   * - ``string``
     - ``Lua::Str``
   * - ``table``
     - ``Lua::Table``
   * - ``function``
     - ``Lua::Function``
   * - ``userdata``
     - ``Lua::Userdata``
   * - ``thread``
     - ``Lua::Coroutine``

``Lua.type_name(value)`` returns the Lua type name, and
``Lua.truthy?(value)`` whether Lua treats the value as true.

To work with plain Crystal types instead, use the converting API of
`Embedding <embedding.rst>`_.

.. contents::
   :local:

Numbers
-------

Lua integers are always ``Int64``: write ``10_i64``, not ``10``, where a
``Lua::Value`` is expected (a ``Table`` key, say). The converting API takes
any integer.

Strings
-------

``Lua::Str`` is an immutable byte string; Lua strings need not be valid
UTF-8. ``Str.new("text")`` creates one, ``#to_s`` converts back,
``#to_slice`` gives the bytes, and ``==`` compares with both ``Str`` and
``String``.

Results from Lua hold ``Str``, never ``String``, so
``lua.call(f) == ["x"]`` is false; convert first, or pass ``as:``.

Tables
------

``Lua::Table`` gives raw access, without metamethods:

.. code-block:: crystal

   t = Lua::Table.new
   t[1_i64] = Lua::Str.new("one")
   t[Lua::Str.new("key")] = 2.5
   t.size                    # => 1 (the border, like the # operator)
   t.each { |key, value| p key, value }
   t.metatable = Lua::Table.new

``Table.new(narray = 0, nhash = 0)`` preallocates; a negative size raises
``ArgumentError``, as does setting a ``nil`` or NaN key. Float keys with an
integer value are stored as integers, as in Lua: ``3.0`` is stored as ``3``.

Userdata
--------

``Lua::Userdata.new(object = nil, metatable = nil)`` wraps a Crystal
reference for Lua code; ``#object?(Type)`` returns it back, or ``nil`` when
it is not a ``Type``. Exposed classes build their userdata automatically;
see `Exposing classes <exposing.rst>`_.

Identity
--------

Checking that a value is a given object needs a cast first, as in
``value.as(Lua::Table).should be table``.
