module Lua
  # Marks a class whose instances convert to Lua userdata with `to_lua`.
  #
  # Lua code reads properties with `obj.name`, assigns them with
  # `obj.name = value` and calls methods with `obj:name(args)`; `tostring`
  # returns the result of `to_s`, and `==` compares the objects with `==`.
  # `from_lua` returns the object wrapped by such a userdata.
  #
  # ```
  # @[Lua::Expose]
  # class Counter
  #   property count = 0_i64
  #
  #   def add(n : Int64 = 1) : Int64
  #     @count += n
  #   end
  # end
  #
  # lua = Lua::State.new
  # lua["counter"] = Counter.new
  # lua.eval("counter:add(2); counter.count = counter.count * 10; return counter.count") # => 20
  # ```
  #
  # The class itself converts to a table whose `new` function calls its
  # constructors, the non-private `initialize` methods of the nearest class
  # declaring any, selected as overloads are:
  #
  # ```
  # lua["Counter"] = Counter
  # lua.eval("return Counter.new():add(5)") # => 5
  # ```
  #
  # A constructor parameter that assigns an instance variable (`@count`)
  # without a restriction takes the variable's type.
  #
  # The public instance methods declared in the class are exposed, under
  # their name without a trailing `?`. Methods without parameters whose body
  # just reads an instance variable, the ones `getter` and `property`
  # define, are read as properties, and setters (`name=`) define writable
  # properties. Not exposed are methods taking a block, methods that
  # override methods of `Reference` (such as `to_s`), and methods whose
  # name is not a Lua identifier (operators, `save!`), unless `Member`
  # gives them a name. Members of an ancestor class that is also marked
  # with `Expose` are inherited; subclasses that are not marked convert
  # like their exposed ancestor.
  #
  # Every parameter of an exposed method needs a type restriction; splat
  # parameters and free variables are not supported (the compiler reports
  # such methods, which must then be ignored with `Member` or made
  # non-public). Arguments convert as for `Proc#to_lua`. Missing trailing
  # arguments take the parameter defaults. Of overloads, the first, in
  # Crystal's overload order, that takes as many arguments as given and
  # accepts them is called; if none does, one taking that many arguments, or
  # else one taking more, reports the argument error.
  #
  # Only public classes can be exposed. Each conversion creates a new userdata,
  # so two userdata for the same object compare equal but are different
  # table keys.
  annotation Expose
  end

  # Changes how a method or property of a class marked with `Expose` is
  # seen from Lua.
  #
  # * `name: "lua_name"` exposes it under another name.
  # * `ignore: true` hides it.
  # * `property: true` reads a method without parameters as a property.
  #
  # On a property defined with `getter` or `property`, the annotation goes
  # on the declaration and applies to both the reader and the writer:
  #
  # ```
  # @[Lua::Expose]
  # class Account
  #   @[Lua::Member(ignore: true)]
  #   property password = ""
  #
  #   @[Lua::Member(name: "is_empty")]
  #   def empty? : Bool
  #     true
  #   end
  # end
  # ```
  annotation Member
  end

  module Bridge
    private INDEX_KEY    = Str.new("__index")
    private NEWINDEX_KEY = Str.new("__newindex")
    private TOSTRING_KEY = Str.new("__tostring")
    private EQ_KEY       = Str.new("__eq")
    private NEW_KEY      = Str.new("new")

    @@members = {} of Int32 => Members

    # Returns the members exposed by *type*, building them once with the
    # block on top of the members of *parent*.
    def self.members(type : T.class, parent : Members?, & : Members ->) : Members forall T
      @@members[T.crystal_type_id] ||= Members.new(T, parent).tap { |members| yield members }
    end

    # Returns a userdata wrapping *object* with the metatable of *members*
    # in *state*.
    def self.userdata(object : Reference, state : State, members : Members) : Userdata
      Userdata.new(object, state.exposed_metatable(members))
    end

    # Returns the object of type *T* wrapped by the userdata *value*.
    def self.object(value : Value, type : T.class) : T forall T
      value.as?(Userdata).try(&.object?(T)) || raise mismatch(T.name, value)
    end

    # Returns the table an exposed class converts to: *constructor* as its
    # `new` field.
    def self.class_table(constructor : Function) : Table
      Table.new(0, 1).tap { |table| table[NEW_KEY] = constructor }
    end

    # Returns a new metatable for the userdata of a class with *members*.
    protected def self.metatable(members : Members) : Table
      table = Table.new(0, 5)
      table[NAME_KEY] = Str.new(members.name)
      table[INDEX_KEY] = NativeFunction.new(->(co : Coroutine) { members.index(co) })
      table[NEWINDEX_KEY] = NativeFunction.new(->(co : Coroutine) { members.assign(co) })
      table[TOSTRING_KEY] = members.tostring
      table[EQ_KEY] = members.equal
      table
    end

    # The methods and properties of an exposed class.
    class Members
      getter name : String
      protected getter tostring : Function
      protected getter equal : Function
      @methods : Hash(Str, Function)
      @readers : Hash(Str, Proc(Coroutine, Int32))
      @writers : Hash(Str, Proc(Coroutine, Int32))

      def initialize(type : T.class, parent : Members?) forall T
        @name = T.name
        @methods = parent ? parent.@methods.dup : {} of Str => Function
        @readers = parent ? parent.@readers.dup : {} of Str => Proc(Coroutine, Int32)
        @writers = parent ? parent.@writers.dup : {} of Str => Proc(Coroutine, Int32)
        @tostring = Bridge.function(->(object : T) { object.to_s })
        @equal = Bridge.function(->(a : Userdata, b : Userdata) {
          (x = a.object?(T)) && (y = b.object?(T)) ? x == y : false
        })
      end

      def add_method(name : String, function : Function) : Nil
        @methods[Str.new(name)] = function
      end

      def add_reader(name : String, reader : Proc(Coroutine, Int32)) : Nil
        @readers[Str.new(name)] = reader
      end

      def add_writer(name : String, writer : Proc(Coroutine, Int32)) : Nil
        @writers[Str.new(name)] = writer
      end

      # Implements `__index`: pushes the property or method named by the
      # key.
      protected def index(co : Coroutine) : Int32
        key = co.arg(2)
        if key.is_a?(Str)
          if reader = @readers[key]?
            return reader.call(co)
          elsif method = @methods[key]?
            co.push method
            return 1
          end
        end
        co.push nil
        1
      end

      # Implements `__newindex`: assigns the property named by the key.
      protected def assign(co : Coroutine) : Int32
        key = co.arg(2)
        if key.is_a?(Str) && (writer = @writers[key]?)
          writer.call(co)
        else
          co.error("cannot set field '#{ConversionError.path([key] of Value)}' of #{@name}")
        end
      end
    end
  end
end

# :nodoc:
macro finished
  {% for type in Struct.all_subclasses %}
    {% if type.annotation(::Lua::Expose) %}
      {% type.raise "Lua::Expose: #{type} is a struct; only classes can be exposed" %}
    {% end %}
  {% end %}
  {% for type in Reference.all_subclasses %}
    {% if type.annotation(::Lua::Expose) && type.private? %}
      {% type.raise "Lua::Expose: #{type} is private; only public classes can be exposed" %}
    {% elsif type.annotation(::Lua::Expose) %}
      class {{ type }}
        # :nodoc:
        def to_lua(state : ::Lua::State) : ::Lua::Value
          ::Lua::Bridge.userdata(self, state, {{ type }}.lua_members)
        end

        # :nodoc:
        def self.from_lua(value : ::Lua::Value, state : ::Lua::State) : self
          ::Lua::Bridge.object(value, self)
        end

        # :nodoc:
        def self.to_lua(state : ::Lua::State) : ::Lua::Value
          {% verbatim do %}
            {% begin %}
              {% type = @type.instance %}
              {% if type.abstract? %}
                {% type.raise "Lua::Expose: #{type} is abstract; it has no constructor for Lua" %}
              {% end %}
              # The constructors are those of the nearest class declaring any.
              {% owner = ([type] + type.ancestors).find { |t| t.methods.any? { |m| m.name == "initialize" } } %}
              {% inits = owner ? owner.methods.select { |m| m.name == "initialize" } : [] of Nil %}
              {% inits = inits.reject { |m| m.visibility == :private || m.accepts_block? || (m.annotation(::Lua::Member) && m.annotation(::Lua::Member)[:ignore]) } %}
              ::Lua::Bridge.class_table(::Lua::Bridge.method({
                {% if inits.empty? %}
                  ->{ {{ type }}.new },
                {% end %}
                {% for m in inits %}
                  {% if m.splat_index || !m.double_splat.is_a?(Nop) || !m.free_vars.empty? %}
                    {% m.raise "Lua::Expose: #{type}#initialize has splat parameters or free variables; ignore it with @[Lua::Member(ignore: true)]" %}
                  {% end %}
                  {% types = m.args.map do |a|
                       var = type.instance_vars.find { |v| v.name.stringify == a.name.stringify }
                       if a.restriction.is_a?(Self)
                         type
                       elsif !a.restriction.is_a?(Nop)
                         a.restriction
                       elsif var
                         var.type
                       else
                         a.raise "Lua::Expose: parameter '#{a.name}' of #{type}#initialize needs a type restriction; or ignore it with @[Lua::Member(ignore: true)]"
                       end
                     end %}
                  {% required = m.args.reject { |a| !a.default_value.is_a?(Nop) }.size %}
                  {% for c in (required..m.args.size) %}
                    ->({% for a, i in m.args[0...c] %} arg{{ i }} : ({{ types[i] }}), {% end %}) {
                      {{ type }}.new({% for i in 0...c %} arg{{ i }}, {% end %})
                    },
                  {% end %}
                {% end %}
              }, {{ inits.size > 1 }}))
            {% end %}
          {% end %}
        end

        # :nodoc:
        def self.lua_members : ::Lua::Bridge::Members
          {% verbatim do %}
            {% begin %}
              {% type = @type.instance %}
              {% parent = type.ancestors.find(&.annotation(::Lua::Expose)) %}
              {% groups = {} of Nil => Nil %}
              ::Lua::Bridge.members({{ type }}, {% if parent %} {{ parent }}.lua_members {% else %} nil {% end %}) do |members|
                {% for m in type.methods %}
                  {% ann = m.annotation(::Lua::Member) %}
                  {% plain = m.name.stringify.gsub(/[?=]\z/, "") %}
                  {% ivar = nil %}
                  {% if m.args.empty? && m.body.is_a?(InstanceVar) %}
                    {% ivar = m.body %}
                  {% elsif m.args.size == 1 && m.body.is_a?(Assign) && m.body.target.is_a?(InstanceVar) %}
                    {% ivar = m.body.target %}
                  {% end %}
                  {% if ivar && !ann && ivar.stringify == "@#{plain.id}" %}
                    {% var = type.instance_vars.find { |v| "@#{v.name}" == ivar.stringify } %}
                    {% found = var && var.annotation(::Lua::Member) %}
                    {% if found %}
                      # The annotation of a method assigning the instance variable shows on it too.
                      {% leaked = ([type] + type.ancestors).any? do |t|
                           t.methods.any? do |d|
                             d.annotation(::Lua::Member) &&
                               d.annotation(::Lua::Member).filename == found.filename &&
                               d.annotation(::Lua::Member).line_number == found.line_number
                           end
                         end %}
                      {% ann = found unless leaked %}
                    {% end %}
                  {% end %}
                  {% lua_name = (ann && ann[:name]) || plain %}
                  {% skip = m.visibility != :public || (ann && ann[:ignore]) || m.accepts_block? %}
                  {% skip = skip || ["initialize", "finalize", "to_lua"].includes?(m.name.stringify) %}
                  {% skip = skip || (!ann && ::Reference.has_method?(m.name)) %}
                  {% skip = skip || (!(ann && ann[:name]) && !(plain =~ /\A[A-Za-z_][A-Za-z0-9_]*\z/)) %}
                  {% unless skip %}
                    {% if m.args.empty? && (m.body.is_a?(InstanceVar) || (ann && ann[:property])) %}
                      members.add_reader({{ lua_name }}, ::Lua::Bridge.accessor(->(receiver : {{ type }}) { receiver.{{ m.name }} }, {{ lua_name }}))
                    {% else %}
                      {% if m.splat_index || !m.double_splat.is_a?(Nop) || !m.free_vars.empty? %}
                        {% m.raise "Lua::Expose: #{type}##{m.name} has splat parameters or free variables; ignore it with @[Lua::Member(ignore: true)]" %}
                      {% end %}
                      {% for a in m.args %}
                        {% if a.restriction.is_a?(Nop) %}
                          {% m.raise "Lua::Expose: parameter '#{a.name}' of #{type}##{m.name} needs a type restriction; or ignore the method with @[Lua::Member(ignore: true)]" %}
                        {% end %}
                      {% end %}
                      {% if m.args.size == 1 && m.name.stringify =~ /\A[A-Za-z_][A-Za-z0-9_]*=\z/ %}
                        {% a = m.args[0] %}
                        members.add_writer({{ lua_name }}, ::Lua::Bridge.accessor(->(receiver : {{ type }}, value : ({{ a.restriction.is_a?(Self) ? type : a.restriction }})) { receiver.{{ m.name }}(value) }, {{ lua_name }}))
                      {% else %}
                        {% groups[lua_name] = (groups[lua_name] || [] of Nil) + [m] %}
                      {% end %}
                    {% end %}
                  {% end %}
                {% end %}
                {% for lua_name, defs in groups %}
                  members.add_method({{ lua_name }}, ::Lua::Bridge.method({
                    {% for m in defs %}
                      {% required = m.args.reject { |a| !a.default_value.is_a?(Nop) }.size %}
                      {% for c in (required..m.args.size) %}
                        ->(receiver : {{ type }}, {% for a, i in m.args[0...c] %} arg{{ i }} : ({{ a.restriction.is_a?(Self) ? type : a.restriction }}), {% end %}) {
                          receiver.{{ m.name }}({% for i in 0...c %} arg{{ i }}, {% end %})
                        },
                      {% end %}
                    {% end %}
                  }, {{ defs.size > 1 }}))
                {% end %}
              end
            {% end %}
          {% end %}
        end
      end
    {% end %}
  {% end %}
end
