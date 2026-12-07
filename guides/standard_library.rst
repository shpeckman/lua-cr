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

The ``io``, ``os`` and ``package`` libraries are not available yet.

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

- ``dofile``, ``loadfile`` and ``require`` are absent: Lua code cannot read
  files.
- ``collectgarbage`` reports and stores its settings, but Crystal's
  collector does the work: ``"collect"`` and ``"step"`` run a full
  collection, ``"count"`` returns the heap in use in KiB, and the other
  options have no effect on collection. The default mode is incremental.
- Weak tables (``__mode``) hold their keys and values strongly, and
  finalizers (``__gc``) never run.
- ``print`` writes to ``STDOUT``; ``warn`` (after ``warn("@on")``) writes to
  ``STDERR``.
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
- ``debug.debug`` reads commands from ``STDIN`` and writes to ``STDERR``.
