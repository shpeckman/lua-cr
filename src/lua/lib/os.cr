module Lua
  # Calendar functions of the C library that Crystal does not bind.
  private lib LibCTime
    fun strftime(s : LibC::Char*, max : LibC::SizeT, format : LibC::Char*, tm : LibC::Tm*) : LibC::SizeT
    fun clock : LibC::Long
  end

  private module Lib
    # The operating system library ('loslib.c'). Files go through the file
    # system of the state, `os.getenv` reads `State#env`, `os.exit` ends the
    # running call and `os.execute` needs `Library::Process`.
    module OsLib
      NAME = Str.new("os")

      FUNCTIONS = {
        {Str.new("clock"), NativeFunction.new(->OsLib.os_clock(Coroutine))},
        {Str.new("date"), NativeFunction.new(->OsLib.os_date(Coroutine))},
        {Str.new("difftime"), NativeFunction.new(->OsLib.os_difftime(Coroutine))},
        {Str.new("exit"), NativeFunction.new(->OsLib.os_exit(Coroutine))},
        {Str.new("getenv"), NativeFunction.new(->OsLib.os_getenv(Coroutine))},
        {Str.new("remove"), NativeFunction.new(->OsLib.os_remove(Coroutine))},
        {Str.new("rename"), NativeFunction.new(->OsLib.os_rename(Coroutine))},
        {Str.new("setlocale"), NativeFunction.new(->OsLib.os_setlocale(Coroutine))},
        {Str.new("time"), NativeFunction.new(->OsLib.os_time(Coroutine))},
        {Str.new("tmpname"), NativeFunction.new(->OsLib.os_tmpname(Coroutine))},
      }

      EXECUTE = {Str.new("execute"), NativeFunction.new(->OsLib.os_execute(Coroutine))}

      # Categories of `os.setlocale`.
      LOCALE_CATEGORIES = {"all", "collate", "ctype", "monetary", "numeric", "time"}
      # The only locale: numbers, dates and character classes follow "C".
      C_LOCALE = Str.new("C")

      # Conversions `os.date` accepts, in blocks of growing length separated
      # by '|' ('LUA_STRFTIMEOPTIONS', C99).
      STRFTIME_OPTIONS = "aAbBcCdDeFgGhHIjmMnprRStTuUVwWxXyYzZ%||EcECExEXEyEYOdOeOHOIOmOMOSOuOUOVOwOWOy"

      # Ticks per second of `LibCTime.clock` (POSIX 'CLOCKS_PER_SEC').
      CLOCKS_PER_SEC = 1_000_000.0

      # Size of the buffer for one conversion ('SIZETIMEFMT').
      SIZE_TIME_FMT = 250

      DEFAULT_FORMAT = Str.new("%c")
      TABLE_FORMAT   = "*t"

      KEYS = {
        year:  Str.new("year"),
        month: Str.new("month"),
        day:   Str.new("day"),
        hour:  Str.new("hour"),
        min:   Str.new("min"),
        sec:   Str.new("sec"),
        yday:  Str.new("yday"),
        wday:  Str.new("wday"),
        isdst: Str.new("isdst"),
      }

      def self.open(state : State) : Nil
        t = Table.new(0, FUNCTIONS.size + 1)
        FUNCTIONS.each { |name, f| t.set(name, f) }
        t.set(*EXECUTE) if state.libraries.process?
        state.register(NAME, t)
      end

      # Runs a shell command; without one, returns whether there is a shell
      # ('os_execute').
      def self.os_execute(co : Coroutine) : Int32
        if co.none_or_nil?(1)
          co.push File::Info.executable?(IoLib::SHELL)
          return 1
        end
        cmd = co.check_str(1)
        state = co.state
        IoLib.flush_outputs(state)
        status = ::Process.run(cmd.to_s, shell: true, input: state.stdin, output: state.stdout, error: state.stderr)
        IoLib.exec_result(co, status)
      rescue ex : IO::Error
        IoLib.file_result(co, ex)
      end

      # Ends the running call from Crystal with `ExitError` ('os_exit').
      def self.os_exit(co : Coroutine) : Int32
        v = co.arg(1)
        code = case v
               when Bool then v ? 0 : 1
               else           co.opt_integer(1, 0_i64).to_i32!
               end
        co.state.exit(co, code)
      end

      def self.os_getenv(co : Coroutine) : Int32
        value = co.state.env[co.check_str(1).to_s]?
        co.push value.try { |v| Str.new(v) }
        1
      end

      def self.os_remove(co : Coroutine) : Int32
        name = co.check_str(1)
        co.state.files.remove(name.to_s)
        IoLib.file_result(co, nil)
      rescue ex : IO::Error
        IoLib.file_result(co, ex, name)
      end

      def self.os_rename(co : Coroutine) : Int32
        from = co.check_str(1)
        to = co.check_str(2)
        co.state.files.rename(from.to_s, to.to_s)
        IoLib.file_result(co, nil)
      rescue ex : IO::Error
        IoLib.file_result(co, ex)
      end

      def self.os_tmpname(co : Coroutine) : Int32
        co.push Str.new(co.state.files.tmpname)
        1
      rescue IO::Error
        co.error("unable to generate a unique filename")
      end

      # Returns "C" when asked for the "C" locale, the current one, or the
      # native one, which is also "C"; `nil` for any other locale
      # ('os_setlocale').
      def self.os_setlocale(co : Coroutine) : Int32
        locale = co.none_or_nil?(1) ? nil : co.check_str(1).to_s
        co.check_option(2, "all", LOCALE_CATEGORIES)
        co.push locale.nil? || locale.in?("", "C", "POSIX") ? C_LOCALE : nil
        1
      end

      # Returns the processor time the program used, in seconds ('os_clock').
      def self.os_clock(co : Coroutine) : Int32
        co.push LibCTime.clock / CLOCKS_PER_SEC
        1
      end

      # Returns the difference in seconds between two times ('os_difftime').
      def self.os_difftime(co : Coroutine) : Int32
        t1 = check_time(co, 1)
        t2 = check_time(co, 2)
        co.push((t1 - t2).to_f)
        1
      end

      # Returns the current time, or the time a date table describes,
      # normalizing the fields of the table ('os_time').
      def self.os_time(co : Coroutine) : Int32
        if co.none?(1) || co.arg(1).nil?
          co.push ::Time.utc.to_unix
          return 1
        end
        t = co.check_table(1)
        tm = LibC::Tm.new
        tm.tm_year = get_field(co, t, KEYS[:year], -1, 1900)
        tm.tm_mon = get_field(co, t, KEYS[:month], -1, 1)
        tm.tm_mday = get_field(co, t, KEYS[:day], -1, 0)
        tm.tm_hour = get_field(co, t, KEYS[:hour], 12, 0)
        tm.tm_min = get_field(co, t, KEYS[:min], 0, 0)
        tm.tm_sec = get_field(co, t, KEYS[:sec], 0, 0)
        isdst = t.get(KEYS[:isdst])
        tm.tm_isdst = isdst.nil? ? -1 : (Values.truthy?(isdst) ? 1 : 0)
        time = LibC.mktime(pointerof(tm))
        set_all_fields(t, tm)
        if time == -1
          co.error("time result cannot be represented in this installation")
        end
        co.push time.to_i64
        1
      end

      # Formats a time as a string, or returns its date table for the
      # format "*t" ('os_date').
      def self.os_date(co : Coroutine) : Int32
        format = co.opt_str(1, DEFAULT_FORMAT).to_slice
        time = co.none?(2) || co.arg(2).nil? ? ::Time.utc.to_unix : check_time(co, 2)
        utc = format.size > 0 && format[0] == '!'.ord
        format = format[1..] if utc
        tm = LibC::Tm.new
        t = time
        result = utc ? LibC.gmtime_r(pointerof(t), pointerof(tm)) : LibC.localtime_r(pointerof(t), pointerof(tm))
        co.error("date result cannot be represented in this installation") if result.null?
        if format == TABLE_FORMAT.to_slice
          table = Table.new(0, KEYS.size)
          set_all_fields(table, tm)
          co.push table
        else
          co.push strftime(co, format, tm)
        end
        1
      end

      # Returns *format* with each conversion replaced through `strftime`,
      # raising an argument error on an invalid one.
      private def self.strftime(co : Coroutine, format : Bytes, tm : LibC::Tm) : Str
        buffer = Bytes.new(SIZE_TIME_FMT)
        spec = Bytes.new(4)
        b = IO::Memory.new
        i = 0
        while i < format.size
          c = format[i]
          i += 1
          if c != '%'.ord
            b.write_byte(c)
            next
          end
          conv = format[i..]
          length = option_length(conv)
          co.arg_error(1, "invalid conversion specifier '%#{String.new(conv)}'") if length == 0
          spec[0] = '%'.ord.to_u8
          conv[0, length].copy_to(spec + 1)
          spec[length + 1] = 0_u8
          n = LibCTime.strftime(buffer, buffer.size, spec, pointerof(tm))
          b.write(buffer[0, n])
          i += length
        end
        StrLib.result(b)
      end

      # Returns the length of the valid conversion *conv* starts with, or 0
      # ('checkoption').
      private def self.option_length(conv : Bytes) : Int32
        options = STRFTIME_OPTIONS.to_slice
        length = 1
        j = 0
        while j < options.size && length <= conv.size
          if options[j] == '|'.ord
            length += 1
          elsif options[j, length] == conv[0, length]
            return length
          end
          j += length
        end
        0
      end

      # Returns argument *arg* as a time ('l_checktime').
      private def self.check_time(co : Coroutine, arg : Int32) : Int64
        co.check_integer(arg)
      end

      # Returns field *key* of the date table *t* less *delta*, or *default*
      # when it is absent; raises when the field is missing without a
      # default, not an integer or out of range ('getfield').
      private def self.get_field(co : Coroutine, t : Table, key : Str, default : Int32, delta : Int32) : Int32
        v = t.get(key)
        res = Numbers.to_integer?(v)
        unless res
          co.error("field '#{key}' is not an integer") unless v.nil?
          co.error("field '#{key}' missing in date table") if default < 0
          return default
        end
        unless res >= 0 ? res - delta <= Int32::MAX : Int32::MIN + delta <= res
          co.error("field '#{key}' is out-of-bound")
        end
        (res - delta).to_i32
      end

      # Stores the fields of *tm* in the date table *t* ('setallfields').
      private def self.set_all_fields(t : Table, tm : LibC::Tm) : Nil
        t.set(KEYS[:year], tm.tm_year.to_i64 + 1900)
        t.set(KEYS[:month], tm.tm_mon.to_i64 + 1)
        t.set(KEYS[:day], tm.tm_mday.to_i64)
        t.set(KEYS[:hour], tm.tm_hour.to_i64)
        t.set(KEYS[:min], tm.tm_min.to_i64)
        t.set(KEYS[:sec], tm.tm_sec.to_i64)
        t.set(KEYS[:yday], tm.tm_yday.to_i64 + 1)
        t.set(KEYS[:wday], tm.tm_wday.to_i64 + 1)
        t.set(KEYS[:isdst], tm.tm_isdst > 0) if tm.tm_isdst >= 0
      end
    end
  end
end
