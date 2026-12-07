=========
The state
=========

A ``Lua::State`` is an independent interpreter with its own global variables
and standard libraries. It is not thread-safe: use it from one fiber at a
time. A state stays usable after any error.

.. contents::
   :local:

Creating a state
----------------

``Lua::State.new(libraries = Lua::Library::Sandbox)`` creates a state with the
selected standard libraries; see `Sandboxing <sandboxing.rst>`_.

Running code
------------

.. code-block:: crystal

   lua = Lua::State.new
   lua.eval("return 6 * 7") # => 42

   lua["limit"] = 10_i64
   lua.eval(<<-LUA)
     function count(n)
       local total = 0
       for i = 1, n do total = total + i end
       return total
     end
     LUA
   lua.call(lua["count"], lua["limit"]) # => [55]

- ``#eval(source, chunkname = nil)`` runs a chunk and returns its first
  result, or ``nil``.
- ``#load(source, chunkname = nil)`` compiles a chunk into a
  ``Lua::Function`` without running it. *source* is a ``String`` or
  ``Bytes``, and may be a binary chunk (see `Standard library
  <standard_library.rst>`_).
- ``#call(function, *args)`` calls any callable value, a function or a table
  with ``__call``, and returns all its results as an ``Array(Lua::Value)``.

Globals
-------

``#[](name)`` and ``#[]=(name, value)`` read and write global variables,
without metamethods. ``#globals`` returns the table of globals.

``#call`` and ``#[]=`` take any convertible Crystal value, and ``#eval``,
``#call`` and ``#[]`` take an ``as:`` type to convert results:

.. code-block:: crystal

   lua["limit"] = 10
   lua.eval("return limit + 1", as: Int32) # => 11
   lua["limit", as: Float64]              # => 10.0

`Embedding <embedding.rst>`_ lists the conversions.

Output
------

``print`` writes to ``#stdout``, warnings go to ``#stderr``, and
``debug.debug`` reads commands from ``#stdin``. They default to the
process's ``STDOUT``, ``STDERR`` and ``STDIN``; set any ``IO`` to capture
them:

.. code-block:: crystal

   lua.stdout = out = IO::Memory.new
   lua.eval("print('hi')")
   out.to_s # => "hi\n"

Chunk names
-----------

*chunkname* names the chunk in error messages and tracebacks:

.. list-table::
   :header-rows: 1

   * - chunkname
     - shown as
   * - ``"=input"``
     - ``input:1: ...``
   * - ``"@main.lua"``
     - ``main.lua:1: ...``
   * - ``"name"``
     - ``[string "name"]:1: ...``
   * - ``nil``
     - ``[string "source..."]:1: ...``, from the start of the source
