======
Errors
======

Every exception the shard raises inherits ``Lua::Error``. A state stays
usable after any of them.

.. list-table::
   :header-rows: 1

   * - Exception
     - Raised when
   * - ``Lua::SyntaxError``
     - source or a binary chunk does not compile
   * - ``Lua::RuntimeError``
     - running Lua code fails
   * - ``Lua::LimitError``
     - a `memory or execution limit <sandboxing.rst>`_ is exceeded; a
       ``RuntimeError``
   * - ``Lua::ExitError``
     - Lua code calls ``os.exit``; a ``RuntimeError``
   * - ``Lua::ConversionError``
     - a value does not convert (see `Embedding <embedding.rst>`_)

.. contents::
   :local:

Syntax errors
-------------

The message matches reference Lua, with the `chunk name <state.rst>`_ and
line:

.. code-block:: crystal

   lua.load("return", "=input")
   # raises Lua::SyntaxError: input:1: unexpected symbol near <eof>

A malformed binary chunk reads ``name: bad binary format (truncated chunk)``;
other reasons are ``not a binary chunk``, ``version mismatch``,
``corrupted chunk`` and the like. *name* is ``binary string`` when no chunk
name is given.

Runtime errors
--------------

``RuntimeError#value`` is the error object Lua code raised, which may be any
value. ``#message`` is the string or number, or
``(error object is a X value)`` for other types:

.. code-block:: crystal

   begin
     lua.eval("error({code = 7})")
   rescue ex : Lua::RuntimeError
     ex.value.as(Lua::Table)[Lua::Str.new("code")] # => 7
     ex.message                                     # => "(error object is a table value)"
   end

``RuntimeError#traceback`` holds the Lua stack traceback of the error, in
the format of ``debug.traceback``:

.. code-block:: crystal

   begin
     lua.eval("local function f() error('boom') end\nf()", "=chunk")
   rescue ex : Lua::RuntimeError
     ex.message   # => "chunk:1: boom"
     ex.traceback # => "stack traceback:\n\t[C]: in global 'error'\n\tchunk:1: in local 'f'\n\tchunk:2: in main chunk"
   end

Tracebacks end at the outermost Lua call; they have no ``[C]: in ?`` line for
the host program.

An exception raised by a Crystal proc called from Lua reaches the host as a
``RuntimeError`` whose ``#cause`` is the exception, also when it passes
through procs that call Lua back; see `Embedding <embedding.rst>`_.

Integer division by zero raises ``attempt to divide by zero``, and integer
modulo by zero ``attempt to perform 'n%0'``, as in reference Lua.

Limit errors
------------

``Lua::LimitError`` has the message ``instruction limit exceeded``,
``time limit exceeded`` or ``memory limit exceeded``. ``pcall`` and
``xpcall`` in Lua cannot catch it. Since it is a ``RuntimeError``, rescue
it first:

.. code-block:: crystal

   begin
     lua.eval(source)
   rescue Lua::LimitError
     # runaway code
   rescue ex : Lua::RuntimeError
     # Lua error
   end

Exit
----

``os.exit`` raises ``Lua::ExitError`` from the running ``#call`` or
``#eval``, with the message ``os.exit called``; ``#code`` is the status it
asked for (``0`` for ``true`` or none, ``1`` for ``false``). Like a limit
error, ``pcall`` cannot catch it, and the state stays usable:

.. code-block:: crystal

   begin
     lua.eval("os.exit(3)")
   rescue ex : Lua::ExitError
     ex.code # => 3
   end

Conversion errors
-----------------

``Lua::ConversionError`` names the expected type, the actual Lua type (or
its ``__name``) and the path into nested data:

.. code-block:: text

   number expected, got string at [2]
   number expected, got string at items[2].v
   string expected, got nil at ["a b"]
