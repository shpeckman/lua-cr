module Lua
  private module Lib
    # The input and output library ('liolib.c'): the standard files are
    # the streams of the state, other files come from its file system, and
    # `io.popen` needs `Library::Process`.
    module IoLib
      NAME         = Str.new("io")
      HANDLE_NAME  = Str.new("FILE*")
      INPUT_KEY    = Str.new("_IO_input")
      OUTPUT_KEY   = Str.new("_IO_output")
      INDEX_KEY    = Str.new("__index")
      NAME_KEY     = Str.new("__name")
      FILE_STR     = Str.new("file")
      CLOSED_STR   = Str.new("closed file")
      TOSTR_CLOSED = Str.new("file (closed)")
      EMPTY_STR    = Str.new("")
      EXIT_STR     = Str.new("exit")
      SIGNAL_STR   = Str.new("signal")
      NO_CLOSE     = Str.new("cannot close standard file")
      READ_MODE    = Str.new("r")
      SHELL        = "/bin/sh"

      # Most arguments of `io.lines` and `file:lines` ('MAXARGLINE').
      MAX_ARG_LINE = 250
      # Longest numeral the "n" format reads ('L_MAXLENNUM').
      MAX_LEN_NUM = 200
      # Stack room `read` keeps besides its results ('LUA_MINSTACK').
      MIN_STACK = 20
      # Default buffer size of `setvbuf` ('LUAL_BUFFERSIZE').
      BUFFER_SIZE = 1024
      # Bytes read at a time by "a" and counted reads.
      CHUNK_SIZE = 64 * 1024

      SEEK_MODES = {"set", "cur", "end"}
      BUF_MODES  = {"no", "full", "line"}

      FUNCTIONS = {
        {"close", NativeFunction.new(->IoLib.io_close(Coroutine))},
        {"flush", NativeFunction.new(->IoLib.io_flush(Coroutine))},
        {"input", NativeFunction.new(->IoLib.io_input(Coroutine))},
        {"lines", NativeFunction.new(->IoLib.io_lines(Coroutine))},
        {"open", NativeFunction.new(->IoLib.io_open(Coroutine))},
        {"output", NativeFunction.new(->IoLib.io_output(Coroutine))},
        {"read", NativeFunction.new(->IoLib.io_read(Coroutine))},
        {"tmpfile", NativeFunction.new(->IoLib.io_tmpfile(Coroutine))},
        {"type", NativeFunction.new(->IoLib.io_type(Coroutine))},
        {"write", NativeFunction.new(->IoLib.io_write(Coroutine))},
      }.map { |name, f| {Str.new(name), f} }

      POPEN = {Str.new("popen"), NativeFunction.new(->IoLib.io_popen(Coroutine))}

      METHODS = {
        {"read", NativeFunction.new(->IoLib.f_read(Coroutine))},
        {"write", NativeFunction.new(->IoLib.f_write(Coroutine))},
        {"lines", NativeFunction.new(->IoLib.f_lines(Coroutine))},
        {"flush", NativeFunction.new(->IoLib.f_flush(Coroutine))},
        {"seek", NativeFunction.new(->IoLib.f_seek(Coroutine))},
        {"close", NativeFunction.new(->IoLib.f_close(Coroutine))},
        {"setvbuf", NativeFunction.new(->IoLib.f_setvbuf(Coroutine))},
      }.map { |name, f| {Str.new(name), f} }

      METAMETHODS = {
        {"__gc", NativeFunction.new(->IoLib.f_gc(Coroutine))},
        {"__close", NativeFunction.new(->IoLib.f_gc(Coroutine))},
        {"__tostring", NativeFunction.new(->IoLib.f_tostring(Coroutine))},
      }.map { |name, f| {Str.new(name), f} }

      # A file handle ('luaL_Stream'). A standard file reads or writes the
      # stream the state has at the time.
      class Stream
        # How the handle closes ('closef'); `Closed` once it is closed.
        enum Kind
          Closed
          Standard
          File
          Pipe
        end

        property kind : Kind
        getter process : ::Process?
        @io : IO?
        @state : State?
        # Standard stream of the state: 0 input, 1 output, 2 error.
        @standard = 0
        # Byte pushed back by a read that looked ahead ('ungetc'), or -1.
        @unread = -1
        # Whether the last flush failed, with no write since.
        @flush_failed = false

        def initialize(@kind : Kind, @io : IO?, @readable : Bool, @writable : Bool, @process : ::Process? = nil)
        end

        def self.standard(state : State, index : Int32) : Stream
          stream = new(Kind::Standard, nil, index == 0, index != 0)
          stream.attach(state, index)
          stream
        end

        protected def attach(@state : State, @standard : Int32) : Nil
        end

        def io : IO
          if state = @state
            case @standard
            when 0 then state.stdin
            when 1 then state.stdout
            else        state.stderr
            end
          else
            @io.as(IO)
          end
        end

        # Returns the next byte, or -1 at the end ('getc').
        def getc : Int32
          check_readable
          if (c = @unread) >= 0
            @unread = -1
            return c
          end
          io.read_byte.try(&.to_i32) || -1
        end

        # Pushes *c* back, unless it marks the end ('ungetc').
        def ungetc(c : Int32) : Nil
          @unread = c if c >= 0
        end

        # Appends the bytes up to the next newline to *b*; returns whether
        # it found the newline, which it consumes.
        def read_line(co : Coroutine, b : IO::Memory) : Bool
          check_readable
          if (c = @unread) >= 0
            @unread = -1
            return true if c == '\n'.ord
            b.write_byte(c.to_u8)
          end
          io = self.io
          loop do
            IoLib.count(co, b)
            if peek = io.peek
              return false if peek.empty?
              if i = peek.index('\n'.ord.to_u8)
                b.write(peek[0, i])
                io.skip(i + 1)
                return true
              end
              b.write(peek)
              io.skip(peek.size)
            else
              byte = io.read_byte || return false
              return true if byte == '\n'.ord
              b.write_byte(byte)
            end
          end
        end

        # Appends up to *n* bytes to *b*, fewer at the end.
        def read(co : Coroutine, b : IO::Memory, n : UInt64) : Nil
          check_readable
          if n > 0 && (c = @unread) >= 0
            @unread = -1
            b.write_byte(c.to_u8)
            n -= 1
          end
          buffer = Bytes.new(Math.min(n, CHUNK_SIZE.to_u64))
          io = self.io
          while n > 0
            IoLib.count(co, b)
            got = io.read(buffer[0, Math.min(n, buffer.size.to_u64)])
            break if got == 0
            b.write(buffer[0, got])
            n -= got
          end
        end

        def write(bytes : Bytes) : Nil
          raise IO::Error.from_os_error(nil, Errno::EBADF) unless @writable
          @flush_failed = false
          io.write(bytes)
        end

        def flush : Nil
          io.flush
        rescue ex : IO::Error
          @flush_failed = true
          raise ex
        end

        # Moves to *offset* from *whence* and returns the new position
        # ('fseek' and 'ftell').
        def seek(offset : Int64, whence : IO::Seek) : Int64
          io = self.io
          if io.responds_to?(:seek) && io.responds_to?(:pos)
            offset -= 1 if whence.current? && @unread >= 0
            @unread = -1
            begin
              io.seek(offset, whence)
            rescue ArgumentError
              raise IO::Error.from_os_error(nil, Errno::EINVAL)
            end
            io.pos.to_i64
          else
            raise IO::Error.from_os_error(nil, Errno::ESPIPE)
          end
        end

        # Sets the buffering of output: none, full or by line ('setvbuf').
        def setvbuf(mode : Int32, size : Int64) : Nil
          io = self.io
          return unless io.is_a?(IO::Buffered)
          io.sync = mode == 0
          io.flush_on_newline = mode == 2
          begin
            io.buffer_size = size.clamp(1, Int32::MAX).to_i32
          rescue ArgumentError
            # The buffer is in use: keep its size, as the mode applies.
          end
        end

        # Closes the stream. Output a flush failed to write is dropped, as
        # the C library drops it, so the close repeats no error the flush
        # reported.
        def close : Nil
          @unread = -1
          begin
            io.close
          rescue ex : IO::Error
            raise ex unless @flush_failed
          end
        end

        def to_s(io : IO) : Nil
          io << "file (0x"
          object_id.to_s(io, 16)
          io << ')'
        end

        private def check_readable : Nil
          raise IO::Error.from_os_error(nil, Errno::EBADF) unless @readable
        end
      end

      # Opens the library in *state*, with `io.popen` when it has
      # `Library::Process`
      # ('luaopen_io').
      def self.open(state : State) : Nil
        t = Table.new(0, FUNCTIONS.size + 4)
        FUNCTIONS.each { |name, f| t.set(name, f) }
        t.set(*POPEN) if state.libraries.process?
        mt = Table.new(0, METAMETHODS.size + 2)
        METAMETHODS.each { |name, f| mt.set(name, f) }
        methods = Table.new(0, METHODS.size)
        METHODS.each { |name, f| methods.set(name, f) }
        mt.set(INDEX_KEY, methods)
        mt.set(NAME_KEY, HANDLE_NAME)
        registry = state.registry
        registry.set(HANDLE_NAME, mt)
        {"stdin", "stdout", "stderr"}.each_with_index do |name, i|
          file = Userdata.new(Stream.standard(state, i), mt)
          registry.set(INPUT_KEY, file) if i == 0
          registry.set(OUTPUT_KEY, file) if i == 1
          t.set(Str.new(name), file)
        end
        state.register(NAME, t)
      end

      # Counts a step of a read toward the limits, with *b* as memory in
      # use.
      def self.count(co : Coroutine, b : IO::Memory) : Nil
        state = co.state
        state.count_step(co)
        state.check_memory(co, b.bytesize)
      end

      # Returns the message of *ex* as the C library gives it.
      def self.error_message(ex : Exception) : String
        if (errno = ex.as?(IO::Error).try(&.os_error)).is_a?(Errno)
          errno.message
        else
          ex.message || "(no extra info)"
        end
      end

      # Pushes `true`, or `nil`, the message of *ex* (prefixed by *fname*)
      # and its error number; returns the number of results
      # ('luaL_fileresult').
      def self.file_result(co : Coroutine, ex : Exception?, fname : Str? = nil) : Int32
        unless ex
          co.push true
          return 1
        end
        errno = ex.as?(IO::Error).try(&.os_error)
        message = error_message(ex)
        co.push nil
        co.push Str.new(fname ? "#{fname}: #{message}" : message)
        co.push errno.is_a?(Errno) ? errno.value.to_i64 : 0_i64
        3
      end

      # Pushes the results of a finished command: `true` or `nil`, "exit"
      # or "signal", and the code ('luaL_execresult').
      def self.exec_result(co : Coroutine, status : ::Process::Status) : Int32
        if signal = status.exit_signal?
          co.push nil
          co.push SIGNAL_STR
          co.push signal.value.to_i64
        else
          code = status.exit_code
          co.push code == 0 ? true : nil
          co.push EXIT_STR
          co.push code.to_i64
        end
        3
      end

      # Flushes the outputs of the state before a command runs.
      def self.flush_outputs(state : State) : Nil
        state.stdout.flush
        state.stderr.flush
      end

      # Returns the metatable of file handles of *state*.
      private def self.metatable(state : State) : Table?
        mt = state.registry.get(HANDLE_NAME)
        mt.as?(Table)
      end

      # Returns the stream of *v* when it is a file handle ('luaL_testudata').
      private def self.test_stream(co : Coroutine, v : Value) : Stream?
        return unless v.is_a?(Userdata)
        mt = v.metatable
        v.object?(Stream) if mt && mt.same?(metatable(co.state))
      end

      # 'tolstream'
      private def self.check_stream(co : Coroutine) : Stream
        test_stream(co, co.arg(1)) || co.arg_type_error(1, "FILE*")
      end

      # Returns the stream of argument 1, which must be open ('tofile').
      private def self.to_file(co : Coroutine) : Stream
        s = check_stream(co)
        co.error("attempt to use a closed file") if s.kind.closed?
        s
      end

      # Pushes a handle of *stream* and returns it ('newprefile').
      private def self.push_stream(co : Coroutine, stream : Stream) : Userdata
        mt = metatable(co.state)
        file = Userdata.new(stream, mt)
        co.state.check_finalizer(file, mt)
        co.push file
        file
      end

      # Returns *mode* without the "b" flags, or `nil` when it is not a
      # valid mode of `io.open` ('l_checkmode').
      private def self.file_mode(mode : Bytes) : String?
        return if mode.empty? || !mode[0].unsafe_chr.in?('r', 'w', 'a')
        i = 1
        i += 1 if i < mode.size && mode[i] == '+'.ord
        return unless mode[i..].all?('b'.ord)
        String.new(mode[0, i])
      end

      # Opens *fname* with *mode* (validated) and pushes its handle; raises
      # `IO::Error` when the file system fails.
      private def self.open_file(co : Coroutine, fname : Str, mode : String) : Userdata
        io = co.state.files.open(fname.to_s, mode)
        update = mode.size > 1
        push_stream(co, Stream.new(Stream::Kind::File, io, mode[0] == 'r' || update, mode[0] != 'r' || update))
      end

      # Opens *fname* and pushes its handle, raising a Lua error when it
      # cannot ('opencheck').
      private def self.open_check(co : Coroutine, fname : Str, mode : String) : Userdata
        open_file(co, fname, mode)
      rescue ex : IO::Error
        co.error("cannot open file '#{fname}' (#{error_message(ex)})")
      end

      # Closes *stream*, pushing the results of the close ('aux_close').
      private def self.aux_close(co : Coroutine, s : Stream) : Int32
        case s.kind
        when .standard?
          co.push nil
          co.push NO_CLOSE
          2
        when .pipe?
          s.kind = Stream::Kind::Closed
          s.close rescue nil
          exec_result(co, s.process.as(::Process).wait)
        else
          s.kind = Stream::Kind::Closed
          begin
            s.close
          rescue ex : IO::Error
            return file_result(co, ex)
          end
          file_result(co, nil)
        end
      end

      # Pushes the default file *key* and returns its stream ('getiofile').
      private def self.io_file(co : Coroutine, key : Str) : Stream
        file = co.state.registry.get(key)
        s = test_stream(co, file)
        if s.nil? || s.kind.closed?
          co.error("default #{key.to_s[4..]} file is closed")
        end
        co.push file
        s
      end

      # 'g_iofile'
      private def self.g_iofile(co : Coroutine, key : Str, mode : String) : Int32
        unless co.none_or_nil?(1)
          if fname = co.to_str?(co.ci.func + 1)
            open_check(co, fname, mode)
          else
            to_file(co)
            co.push co.arg(1)
          end
          co.state.registry.set(key, co.pop)
        end
        co.push co.state.registry.get(key)
        1
      end

      def self.io_type(co : Coroutine) : Int32
        co.check_any(1)
        s = test_stream(co, co.arg(1))
        co.push s.nil? ? nil : (s.kind.closed? ? CLOSED_STR : FILE_STR)
        1
      end

      def self.f_tostring(co : Coroutine) : Int32
        s = check_stream(co)
        co.push s.kind.closed? ? TOSTR_CLOSED : Str.new(s.to_s)
        1
      end

      def self.f_close(co : Coroutine) : Int32
        aux_close(co, to_file(co))
      end

      def self.io_close(co : Coroutine) : Int32
        co.push co.state.registry.get(OUTPUT_KEY) if co.none?(1)
        f_close(co)
      end

      def self.f_gc(co : Coroutine) : Int32
        s = check_stream(co)
        aux_close(co, s) unless s.kind.closed?
        0
      end

      def self.io_open(co : Coroutine) : Int32
        fname = co.check_str(1)
        mode = file_mode(co.opt_str(2, READ_MODE).to_slice) || co.arg_error(2, "invalid mode")
        open_file(co, fname, mode)
        1
      rescue ex : IO::Error
        file_result(co, ex, fname)
      end

      def self.io_popen(co : Coroutine) : Int32
        cmd = co.check_str(1)
        mode = co.opt_str(2, READ_MODE).to_s
        co.arg_error(2, "invalid mode") unless mode == "r" || mode == "w"
        state = co.state
        flush_outputs(state)
        begin
          if mode == "r"
            process = ::Process.new(cmd.to_s, shell: true, input: state.stdin, output: :pipe, error: state.stderr)
            io = process.output
          else
            process = ::Process.new(cmd.to_s, shell: true, input: :pipe, output: state.stdout, error: state.stderr)
            io = process.input
          end
        rescue ex : IO::Error
          return file_result(co, ex, cmd)
        end
        push_stream(co, Stream.new(Stream::Kind::Pipe, io, mode == "r", mode == "w", process))
        1
      end

      def self.io_tmpfile(co : Coroutine) : Int32
        files = co.state.files
        begin
          name = files.tmpname
          io = files.open(name, "w+")
          files.remove(name)
        rescue ex : IO::Error
          return file_result(co, ex)
        end
        push_stream(co, Stream.new(Stream::Kind::File, io, true, true))
        1
      end

      def self.io_input(co : Coroutine) : Int32
        g_iofile(co, INPUT_KEY, "r")
      end

      def self.io_output(co : Coroutine) : Int32
        g_iofile(co, OUTPUT_KEY, "w")
      end

      # Pushes the iterator of `lines` reading the file at argument 1 with
      # the formats after it ('aux_lines').
      private def self.aux_lines(co : Coroutine, toclose : Bool) : Nil
        n = co.arg_count - 1
        co.arg_error(MAX_ARG_LINE + 2, "too many arguments") if n > MAX_ARG_LINE
        file = co.arg(1).as(Userdata)
        formats = Array(Value).new(n) { |i| co.arg(i + 2) }
        refs = Array(Value).new(n + 1) { |i| i == 0 ? file : formats[i - 1] }
        co.push NativeFunction.new(->(c : Coroutine) { IoLib.io_readline(c, file, formats, toclose) }, refs)
      end

      def self.f_lines(co : Coroutine) : Int32
        to_file(co)
        aux_lines(co, false)
        1
      end

      def self.io_lines(co : Coroutine) : Int32
        co.push nil if co.none?(1)
        first = co.ci.func + 1
        if co.arg(1).nil?
          co[first] = co.state.registry.get(INPUT_KEY)
          to_file(co)
          toclose = false
        else
          open_check(co, co.check_str(1), "r")
          co[first] = co.pop
          toclose = true
        end
        aux_lines(co, toclose)
        return 1 unless toclose
        co.push nil
        co.push nil
        co.push co[first]
        4
      end

      # The state of `read_number`: the numeral read so far and the
      # look-ahead byte ('RN').
      private class Numeral
        getter buffer = IO::Memory.new
        getter? valid = true
        getter c : Int32

        def initialize(@s : Stream)
          @c = @s.getc
        end

        # Saves the current byte and reads the next ('nextc').
        def next : Bool
          if @buffer.bytesize >= MAX_LEN_NUM
            @valid = false
            return false
          end
          @buffer.write_byte(@c.to_u8)
          @c = @s.getc
          true
        end

        def skip_space : Nil
          while @c.in?(' '.ord, '\t'.ord, '\n'.ord, '\v'.ord, '\f'.ord, '\r'.ord)
            @c = @s.getc
          end
        end

        # 'test2'
        def test(a : Char, b : Char) : Bool
          (@c == a.ord || @c == b.ord) && self.next
        end

        # 'readdigits'
        def digits(hex : Bool) : Int32
          count = 0
          while @c >= 0 && (hex ? @c.unsafe_chr.hex? : @c.unsafe_chr.ascii_number?) && self.next
            count += 1
          end
          count
        end
      end

      # Reads a numeral of at most `MAX_LEN_NUM` bytes and pushes it, or
      # `nil` when it is not a valid number ('read_number').
      private def self.read_number(co : Coroutine, s : Stream) : Bool
        rn = Numeral.new(s)
        rn.skip_space
        count = 0
        hex = false
        rn.test('-', '+')
        if rn.test('0', '0')
          if rn.test('x', 'X')
            hex = true
          else
            count = 1
          end
        end
        count += rn.digits(hex)
        count += rn.digits(hex) if rn.test('.', '.')
        if count > 0 && (hex ? rn.test('p', 'P') : rn.test('e', 'E'))
          rn.test('-', '+')
          rn.digits(false)
        end
        s.ungetc(rn.c)
        number = Numbers.str_to_number(rn.buffer.to_slice) if rn.valid?
        co.push number
        !number.nil?
      end

      private def self.test_eof(co : Coroutine, s : Stream) : Bool
        c = s.getc
        s.ungetc(c)
        co.push EMPTY_STR
        c != -1
      end

      private def self.read_line(co : Coroutine, s : Stream, chop : Bool) : Bool
        b = IO::Memory.new
        newline = s.read_line(co, b)
        b.write_byte('\n'.ord.to_u8) if newline && !chop
        co.push StrLib.result(b)
        newline || b.bytesize > 0
      end

      private def self.read_chars(co : Coroutine, s : Stream, n : UInt64) : Bool
        b = IO::Memory.new
        s.read(co, b, n)
        co.push StrLib.result(b)
        b.bytesize > 0
      end

      # Reads with the formats from argument *first* on and pushes the
      # results ('g_read').
      private def self.g_read(co : Coroutine, s : Stream, first : Int32) : Int32
        nargs = co.arg_count - 1
        success = true
        n = first
        begin
          if nargs == 0
            success = read_line(co, s, true)
            n = first + 1
          else
            co.check_stack(nargs + MIN_STACK)
            while nargs > 0 && success
              nargs -= 1
              case co.arg(n)
              when Int64, Float64
                l = co.check_integer(n)
                success = l == 0 ? test_eof(co, s) : read_chars(co, s, l.to_u64!)
              else
                p = co.check_str(n).to_slice
                p += 1 if p.size > 0 && p[0] == '*'.ord
                case p.empty? ? '\0' : p[0].unsafe_chr
                when 'n' then success = read_number(co, s)
                when 'l' then success = read_line(co, s, true)
                when 'L' then success = read_line(co, s, false)
                when 'a'
                  b = IO::Memory.new
                  s.read(co, b, UInt64::MAX)
                  co.push StrLib.result(b)
                else
                  co.arg_error(n, "invalid format")
                end
              end
              n += 1
            end
          end
        rescue ex : IO::Error
          return file_result(co, ex)
        end
        unless success
          co.pop
          co.push nil
        end
        n - first
      end

      def self.io_read(co : Coroutine) : Int32
        g_read(co, io_file(co, INPUT_KEY), 1)
      end

      def self.f_read(co : Coroutine) : Int32
        g_read(co, to_file(co), 2)
      end

      # The iterator of `lines` ('io_readline').
      def self.io_readline(co : Coroutine, file : Userdata, formats : Array(Value), toclose : Bool) : Int32
        s = file.object?(Stream).as(Stream)
        co.error("file is already closed") if s.kind.closed?
        co.set_top(1)
        co.check_stack(formats.size)
        formats.each { |f| co.push f }
        n = g_read(co, s, 2)
        return n if Values.truthy?(co[co.top - n])
        co.error(co.to_str?(co.top - n + 1).to_s) if n > 1
        if toclose
          co.set_top(0)
          co.push file
          aux_close(co, s)
        end
        0
      end

      # Writes the arguments from *arg* on ('g_write').
      private def self.g_write(co : Coroutine, s : Stream, arg : Int32) : Int32
        nargs = co.arg_count - arg
        total = 0_i64
        nargs.times do
          v = co.arg(arg)
          bytes = v.is_a?(Int64 | Float64) ? Numbers.to_s(v).to_slice : co.check_str(arg).to_slice
          begin
            s.write(bytes)
          rescue ex : IO::Error
            n = file_result(co, ex)
            co.push total
            return n + 1
          end
          total += bytes.size
          arg += 1
        end
        1
      end

      def self.io_write(co : Coroutine) : Int32
        g_write(co, io_file(co, OUTPUT_KEY), 1)
      end

      def self.f_write(co : Coroutine) : Int32
        s = to_file(co)
        co.push co.arg(1)
        g_write(co, s, 2)
      end

      def self.f_seek(co : Coroutine) : Int32
        s = to_file(co)
        op = co.check_option(2, "cur", SEEK_MODES)
        offset = co.opt_integer(3, 0_i64)
        co.push s.seek(offset, IO::Seek.from_value(op))
        1
      rescue ex : IO::Error
        file_result(co, ex)
      end

      def self.f_setvbuf(co : Coroutine) : Int32
        s = to_file(co)
        op = co.check_option(2, nil, BUF_MODES)
        size = co.opt_integer(3, BUFFER_SIZE.to_i64)
        s.setvbuf(op, size)
        file_result(co, nil)
      end

      def self.f_flush(co : Coroutine) : Int32
        flush(co, to_file(co))
      end

      def self.io_flush(co : Coroutine) : Int32
        flush(co, io_file(co, OUTPUT_KEY))
      end

      private def self.flush(co : Coroutine, s : Stream) : Int32
        s.flush
        file_result(co, nil)
      rescue ex : IO::Error
        file_result(co, ex)
      end
    end
  end
end
