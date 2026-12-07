==========
Sandboxing
==========

A state opens only the libraries you select, and limits how long each call
may run.

.. contents::
   :local:

Libraries
---------

``Lua::State.new`` takes the standard libraries to open as ``Lua::Library``
flags:

.. list-table::
   :header-rows: 1

   * - Flag
     - Opens
   * - ``Base``
     - the basic functions (``print``, ``pcall``, ...)
   * - ``Coroutine``
     - ``coroutine``
   * - ``Table``
     - ``table``
   * - ``String``
     - ``string`` and the string metatable
   * - ``Math``
     - ``math``
   * - ``Debug``
     - ``debug``
   * - ``Utf8``
     - ``utf8``
   * - ``Sandbox``
     - ``Base``, ``Coroutine``, ``Table``, ``String``, ``Math``, ``Utf8``
   * - ``All``
     - every library
   * - ``None``
     - nothing

The default, ``Sandbox``, holds the libraries that cannot reach the host
system or break the encapsulation of Lua code. ``debug`` can read and change
any local variable, upvalue or metatable, so it is opt-in:

.. code-block:: crystal

   Lua::State.new(Lua::Library::Sandbox | Lua::Library::Debug)
   Lua::State.new(Lua::Library::Base | Lua::Library::Math)

No library reads files: ``dofile``, ``loadfile``, ``require``, ``io``,
``os`` and ``package`` are absent.

Execution limits
----------------

Two limits stop runaway code. Each applies to every ``#call`` and ``#eval``
separately, and covers the coroutines and nested calls they run:

.. code-block:: crystal

   lua.instruction_limit = 1_000_000 # VM instructions
   lua.time_limit = 100.milliseconds
   lua.eval("while true do end") # raises Lua::LimitError
   lua.instruction_limit = nil   # no limit

The getters return ``Int64?`` and ``Time::Span?``.

Exceeding a limit raises ``Lua::LimitError`` with the message
``instruction limit exceeded`` or ``time limit exceeded``. Lua code cannot
catch it: ``pcall`` and ``xpcall`` pass it on. A library function written in
Crystal, such as ``string.rep``, counts as one instruction and finishes
before the time limit applies.

Memory use cannot be limited.

Untrusted code
--------------

Like reference Lua, the loader checks the header of a binary chunk but not
its code: a corrupted or crafted binary chunk can crash the process. Load
binary chunks only from trusted sources. When running untrusted Lua code,
restrict its ``load`` to text chunks:

.. code-block:: crystal

   lua.eval(<<-LUA)
     local load = load
     _G.load = function(chunk, name, mode, ...)
       return load(chunk, name, "t", ...)
     end
     LUA

``State#load`` accepts binary chunks too: pass it only trusted ones.
