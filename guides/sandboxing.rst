==========
Sandboxing
==========

A state opens only the libraries you select, limits the memory it holds,
and limits how long each call may run.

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
   * - ``BinaryChunks``
     - lets ``load`` in Lua accept binary chunks
   * - ``Package``
     - ``require`` and ``package``, without access to files
   * - ``Os``
     - ``os``, without ``os.execute``
   * - ``Io``
     - ``io``, without ``io.popen``
   * - ``Process``
     - ``io.popen`` and ``os.execute``, which run shell commands
   * - ``Sandbox``
     - ``Base``, ``Coroutine``, ``Table``, ``String``, ``Math``, ``Utf8``,
       ``Package``, ``Os``, ``Io``
   * - ``All``
     - every library
   * - ``None``
     - nothing

The default, ``Sandbox``, holds the libraries that cannot reach the host
system or break the encapsulation of Lua code. ``debug`` can read and change
any local variable, upvalue or metatable, and ``Process`` runs any command
of the host, so they are opt-in:

.. code-block:: crystal

   Lua::State.new(Lua::Library::Sandbox | Lua::Library::Debug)
   Lua::State.new(Lua::Library::Base | Lua::Library::Math)

Files and the host
------------------

Lua code reaches only what the state hands it:

- ``io.read``, ``io.write``, ``print`` and warnings use ``#stdin``,
  ``#stdout`` and ``#stderr``. A read blocks until its stream has data and
  is not interrupted by ``time_limit``: give untrusted code an ``IO`` that
  never waits, such as an ``IO::Memory``.
- ``io.open``, ``io.lines``, ``io.input``, ``io.output``, ``io.tmpfile``,
  ``os.remove``, ``os.rename``, ``os.tmpname``, ``dofile`` and ``loadfile``
  use the file system of the state. Without one, the default, every file
  fails to open with ``Permission denied``.
- ``os.getenv`` reads ``#env``, a ``Hash(String, String)``, empty by
  default.
- ``require`` gets modules only from ``package.preload`` and the module
  loader the host sets (see `Standard library
  <standard_library.rst#modules>`_).

.. code-block:: crystal

   lua.file_system = Lua::FileSystem::Host.new("data", read_only: true)
   lua.file_system = Lua::FileSystem::Memory.new({"init.lua" => "return 1"})
   lua.env = {"LANG" => "C"}

``FileSystem::Host.new(root = nil, *, read_only = false)`` uses the files of
the host. With a ``root``, every path is relative to it: ``/`` names the
root, ``..`` stops there and symbolic links leading outside it fail.
``read_only`` refuses writes, removals and renames with ``Read-only file
system``. ``FileSystem::Memory`` keeps files in memory: ``fs["name"]?``
returns their bytes and ``fs["name"] = data`` sets them. A subclass of
``Lua::FileSystem`` defines ``open(path, mode) : IO``, ``remove``,
``rename`` and ``tmpname``, raising ``File::Error`` for failures.

``os.exit`` ends the running ``#call`` or ``#eval`` with ``Lua::ExitError``,
whose ``#code`` is the requested status; ``pcall`` cannot catch it. Closing
the state is the host's choice, as the process never exits.

Execution limits
----------------

Two limits stop runaway code. Each applies to every ``#call`` and ``#eval``
separately, and covers the coroutines and nested calls they run; a limit set
from a proc while a call runs applies to the rest of that call:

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
before the time limit applies. Pattern matching (``string.find``,
``match``, ``gmatch`` and ``gsub``) and ``table.sort`` are the exceptions:
they count their steps as instructions and stop at either limit.

Memory limit
------------

``memory_limit`` caps the memory the values of a state take, in bytes:

.. code-block:: crystal

   lua.memory_limit = 64 * 1024 * 1024
   lua.eval("local t = {} while true do t[#t + 1] = {} end") # raises Lua::LimitError
   lua.memory_limit = nil # no limit

Unlike the execution limits, it covers everything the state holds, not what
one call does: globals and values set from Crystal count too. A ``#call`` or
``#eval`` during which the state grows past the limit raises
``Lua::LimitError`` with the message ``memory limit exceeded``, which Lua
code cannot catch. Memory that Lua code no longer reaches does not count,
so code that allocates and drops values runs under a limit far below its
total allocation. Once a call fails, free memory before the next one, for
example by clearing globals with ``#[]=``.

The size is an estimate of the Lua values: strings, tables, functions,
coroutines and userdata. The Crystal objects behind userdata and the memory
of the host are not counted. The state is measured from time to time, not on
every allocation, so it can exceed the limit by up to an eighth before the
error; ``string.rep``, concatenation, ``table.concat``, ``string.gsub`` and
``table.create`` check before they allocate.

Untrusted code
--------------

Like reference Lua, the loader checks the header of a binary chunk but not
its code: a corrupted or crafted binary chunk can crash the process. So
``load`` in Lua refuses binary chunks, whatever mode it is given, unless the
state was created with ``BinaryChunks``:

.. code-block:: crystal

   lua = Lua::State.new
   lua.eval("return select(2, load(string.dump(function() end)))")
   # => "attempt to load a binary chunk (binary chunks are disabled)"

   trusted = Lua::State.new(Lua::Library::Sandbox | Lua::Library::BinaryChunks)

``State#load`` always accepts binary chunks: pass it only trusted ones.
