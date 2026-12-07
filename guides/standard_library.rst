================
Standard library
================

lua-cr runs Lua 5.5: ``global`` declarations, ``<const>`` and ``<close>``
locals, named varargs (``function f(...t)``) and read-only for-loop
variables included. Bytecode and error messages match reference Lua 5.5.1.

.. contents::
   :local:

Libraries
---------

The basic functions are ``assert``, ``collectgarbage``, ``error``,
``getmetatable``, ``ipairs``, ``load``, ``next``, ``pairs``, ``pcall``,
``print``, ``rawequal``, ``rawget``, ``rawlen``, ``rawset``, ``select``,
``setmetatable``, ``tonumber``, ``tostring``, ``type``, ``warn``,
``xpcall``, ``_G`` and ``_VERSION``.

The ``coroutine``, ``string``, ``table``, ``math`` and ``utf8`` libraries are
complete, including string patterns, ``string.format``,
``string.pack``/``unpack`` and the arithmetic coercion of numeric strings
(``"10" + 1`` is ``11``). Strings have a metatable, so ``("x"):upper()``
works. Coroutines yield across ``pcall``, metamethods and iterators, as in
reference Lua.

The ``debug`` library is loaded on request (``Lua::Library::Debug``; see
`Sandboxing <sandboxing.rst>`_).

The ``io`` and ``os`` libraries are complete over the streams, file system
and environment the state gives them (see `Sandboxing
<sandboxing.rst#files-and-the-host>`_); ``io.popen`` and ``os.execute``
need ``Library::Process`` and run commands with ``/bin/sh``.

Modules
-------

``require`` and ``package`` (``Library::Package``) never read files.
``require`` returns a module from ``package.loaded``, or runs its loader
from ``package.preload``, or asks the module loader of the state for the
module's Lua source:

.. code-block:: crystal

   MODULES = {"greet" => "return {hello = function() return 'hi' end}"}
   lua.module_loader = ->(name : String) { MODULES[name]? }
   lua.module_loader { |name| MODULES[name]? }                    # same, as a block
   lua.eval("return require('greet').hello()") # => "hi"

The loader returns ``nil`` for an unknown module. The source compiles as a
chunk named ``"@name"`` (errors read ``greet:3: ...``) and runs with the
module name as its arguments; what it returns is stored in
``package.loaded``. ``package.searchers`` holds the preload and module
loader searchers and can be changed from Lua; ``package.path``,
``package.cpath``, ``package.searchpath`` and ``package.loadlib`` do not
exist.

Binary chunks
-------------

``string.dump`` produces the same bytes as reference Lua 5.5 on a 64-bit
little-endian machine, and ``State#load`` accepts binary chunks from either
implementation; ``load`` in Lua accepts them only when the state has
``Library::BinaryChunks``. A chunk dumped with ``strip`` set has no line
numbers or local names, so its errors read ``?:?: ...``.

Binary chunks are not verified; see `Untrusted code
<sandboxing.rst#untrusted-code>`_.

Differences from reference Lua
------------------------------

- ``dofile``, ``loadfile`` and ``io`` use ``State#file_system``, and
  ``require`` does not search files.
- ``os.exit`` raises ``Lua::ExitError`` in the host instead of ending the
  process; its ``close`` argument is ignored.
- ``os.setlocale`` knows only the ``"C"`` locale: it returns ``"C"`` for
  ``"C"``, ``"POSIX"``, ``""`` or no locale, and ``nil`` for any other.
- ``io.read`` blocks beyond ``time_limit``, and ``setvbuf`` sizes apply only
  to buffered streams.
- Collections are full, never incremental: ``"collect"`` runs one, as
  does ``"step"`` once its work adds up to the memory in use (every step in
  generational mode), and an automatic one starts after the process
  allocated about ``pause`` percent of what the last collection found
  live. A collection clears weak tables (``__mode``) and calls finalizers
  (``__gc``); Crystal's collector then frees the memory. ``"count"``
  estimates the KiB of Lua values reachable at the last collection plus
  the bytes the process allocated since. The parameters other than
  ``pause`` and ``stepsize`` have no effect.
- A collection only sees values reachable from Lua (globals, registry,
  coroutine stacks, metatables): a value held only by Crystal code can be
  cleared from weak tables, and its ``__gc`` can run while Crystal still
  uses it.
- ``print`` writes to ``State#stdout``; ``warn`` (after ``warn("@on")``)
  writes to ``State#stderr``. They default to ``STDOUT`` and ``STDERR``.
- ``string.upper``, ``string.lower`` and the pattern character classes use
  the "C" locale.
- Floats parse under any C locale the host sets; ``tostring`` follows that
  locale's decimal point, as in reference Lua.
- Each state seeds ``math.random`` from a secure random source; after
  ``math.randomseed(x)`` the sequence equals the reference implementation's.
  ``table.sort`` picks random pivots on arrays over 100 elements, as in C.
- Functions written in Crystal have no upvalues: ``debug.getupvalue`` and
  ``debug.upvalueid`` return ``nil`` for them and ``debug.getinfo`` reports
  ``nups`` as 0. Userdata have no user values (``debug.getuservalue``
  returns ``nil``).
- There is no light userdata: ``debug.upvalueid`` returns a full userdata.
- Hooks set with ``debug.sethook`` belong to the coroutine, not to a
  registry table (``debug.getregistry()._HOOKKEY`` does not exist).
- Tracebacks end at the outermost Lua call; they have no ``[C]: in ?`` line
  for the host program.
- ``debug.debug`` reads commands from ``State#stdin`` and writes to
  ``State#stderr``.
