================
Exposing classes
================

Objects of a class annotated with ``@[Lua::Expose]`` convert to userdata
that Lua code uses like the object:

.. code-block:: crystal

   @[Lua::Expose]
   class Counter
     property count = 0
     getter? done = false

     def add(n : Int32 = 1) : self
       @count += n
       self
     end

     @[Lua::Member(ignore: true)]
     def reset : Nil
       @count = 0
     end
   end

   counter = Counter.new
   lua["c"] = counter
   lua.eval("c:add():add(2); c.count = c.count * 10; return c.done") # => false
   counter.count                                                     # => 30
   lua["c", as: Counter].same?(counter)                              # => true

Only public classes can be exposed; structs cannot (they are copied). Either
is a compile error.

.. contents::
   :local:

Methods
-------

Methods are the public instance methods the class declares or inherits from
exposed ancestors, except those taking a block, operators and other names
that are not identifiers, ``initialize`` and the methods every class has
(``to_s``, ``==``, ``hash``, ``inspect``, ...). Lua calls them with
``obj:name(args)``; arguments and results convert as for `procs
<embedding.rst>`_.

Default arguments may be omitted. Overloads are selected by argument count,
then by the types the arguments convert to, in Crystal's overload order.
Parameters need type restrictions; splats, double splats and free variables
are compile errors (hide such methods with ``ignore: true``).

Fields
------

A getter of an instance variable (``getter``, ``property``, ``getter?``,
minus the ``?``) reads as a field, ``obj.count``; a ``name=`` method makes it
writable, ``obj.count = 1``. Assigning any other field raises
``cannot set field 'z' of Counter``, and a value that does not convert
raises ``bad value for field 'count' (...)``.

Annotations
-----------

``@[Lua::Member]`` adjusts one member:

- ``name: "other"`` renames it.
- ``ignore: true`` hides it.
- ``property: true`` reads a method without arguments as a field.

On ``property`` and ``getter`` the annotation goes on the macro line. The
methods every ``Reference`` has are exposed only when annotated.

Constructors
------------

The class itself converts to a table whose ``new`` function makes objects:

.. code-block:: crystal

   lua["Counter"] = Counter
   lua.eval("return Counter.new():add(5).count") # => 5

``new`` calls the ``initialize`` methods of the nearest class declaring any
(``Object.new`` without arguments when none does), selected by argument
count and types as overloads are. A parameter that assigns an instance
variable (``def initialize(@count = 0)``) takes the variable's type when it
has no restriction. Private constructors and ``ignore: true`` ones are left
out; abstract classes are a compile error when converted.

Metatables and identity
-----------------------

``tostring(obj)`` calls ``to_s``, ``==`` calls ``==``, and the metatable's
``__name`` (used in error messages) is the class name. Each state builds one
metatable per class, at first use.

Each conversion makes a new userdata: two for the same object are ``==`` but
different table keys. Converting back with ``as:`` returns the same object.

Subclasses and generics
-----------------------

Subclasses of an exposed class convert with the members of their nearest
exposed ancestor; annotate them to add their own. Generic classes work.
