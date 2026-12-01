module Lua
  private module Compiler
    # Token kinds ('RESERVED' in llex.h); single-byte tokens are their byte value.
    module Tk
      FIRST_RESERVED = 256

      AND      = 256
      BREAK    = 257
      DO       = 258
      ELSE     = 259
      ELSEIF   = 260
      END      = 261
      FALSE    = 262
      FOR      = 263
      FUNCTION = 264
      GLOBAL   = 265
      GOTO     = 266
      IF       = 267
      IN       = 268
      LOCAL    = 269
      NIL      = 270
      NOT      = 271
      OR       = 272
      REPEAT   = 273
      RETURN   = 274
      THEN     = 275
      TRUE     = 276
      UNTIL    = 277
      WHILE    = 278
      IDIV     = 279
      CONCAT   = 280
      DOTS     = 281
      EQ       = 282
      GE       = 283
      LE       = 284
      NE       = 285
      SHL      = 286
      SHR      = 287
      DBCOLON  = 288
      EOS      = 289
      FLT      = 290
      INT      = 291
      NAME     = 292
      STRING   = 293

      # Printable names of the reserved tokens ('luaX_tokens').
      NAMES = {
        "and", "break", "do", "else", "elseif",
        "end", "false", "for", "function", "global", "goto", "if",
        "in", "local", "nil", "not", "or", "repeat",
        "return", "then", "true", "until", "while",
        "//", "..", "...", "==", ">=", "<=", "~=",
        "<<", ">>", "::", "<eof>",
        "<number>", "<integer>", "<name>", "<string>",
      }

      # Reserved words; 'global' stays a plain name (LUA_COMPAT_GLOBAL).
      RESERVED = begin
        h = {} of Bytes => Int32
        (AND..WHILE).each do |t|
          h[NAMES[t - FIRST_RESERVED].to_slice] = t unless t == GLOBAL
        end
        h
      end
    end

    # A token with its semantic value ('Token' and 'SemInfo').
    record Token, kind : Int32, sem : Int64 | Float64 | Str | Nil = nil

    # Lexical analyzer state ('LexState'), working on a complete source buffer.
    class Lexer
      EOZ = -1

      # Character classes of `lctype.c` (non-UCID): bit 0 alpha, 1 digit,
      # 2 printable, 3 space, 4 hex digit.
      private CTYPE = begin
        t = StaticArray(UInt8, 256).new(0_u8)
        256.times do |c|
          v = 0_u8
          v |= 1 if ('a'.ord <= c <= 'z'.ord) || ('A'.ord <= c <= 'Z'.ord) || c == '_'.ord
          v |= 2 if '0'.ord <= c <= '9'.ord
          v |= 4 if 0x20 <= c <= 0x7e
          v |= 8 if c == 0x20 || (0x09 <= c <= 0x0d)
          v |= 16 if ('0'.ord <= c <= '9'.ord) || ('a'.ord <= c <= 'f'.ord) || ('A'.ord <= c <= 'F'.ord)
          t[c] = v
        end
        t
      end

      getter t : Token = Token.new(0)
      getter linenumber : Int32 = 1
      getter lastline : Int32 = 1
      getter source : Str
      getter dyd : Dyndata
      # Name of the environment upvalue ('_ENV').
      getter envn : Str
      getter brkn : Str
      getter glbn : Str

      @lookahead : Token = Token.new(Tk::EOS)
      @current : Int32 = EOZ
      @pos : Int32 = 0
      @buff : Bytes = Bytes.new(32)
      @blen : Int32 = 0
      @strings = {} of Bytes => Str

      # Creates a lexer for the chunk named *source*, reading *src* and then
      # the pieces *reader* returns ('luaX_setinput').
      def initialize(@src : Bytes, @source : Str, @dyd : Dyndata, @reader : Proc(Bytes?)? = nil)
        @envn = new_string("_ENV".to_slice)
        @brkn = new_string("break".to_slice)
        @glbn = new_string("global".to_slice)
        next_char
      end

      @[AlwaysInline]
      private def self.ctype?(c : Int32, mask : Int32) : Bool
        c >= 0 && CTYPE[c] & mask != 0
      end

      @[AlwaysInline]
      def self.alpha?(c : Int32) : Bool
        ctype?(c, 1)
      end

      @[AlwaysInline]
      def self.alnum?(c : Int32) : Bool
        ctype?(c, 3)
      end

      @[AlwaysInline]
      def self.digit?(c : Int32) : Bool
        ctype?(c, 2)
      end

      @[AlwaysInline]
      def self.print?(c : Int32) : Bool
        ctype?(c, 4)
      end

      @[AlwaysInline]
      def self.space?(c : Int32) : Bool
        ctype?(c, 8)
      end

      @[AlwaysInline]
      def self.xdigit?(c : Int32) : Bool
        ctype?(c, 16)
      end

      @[AlwaysInline]
      private def next_char : Nil
        if @pos < @src.size
          @current = @src.to_unsafe[@pos].to_i32
          @pos += 1
        else
          @current = fill
        end
      end

      # Reads the next piece of source and returns its first character, or
      # `EOZ` once the reader is done ('luaZ_fill').
      private def fill : Int32
        reader = @reader || return EOZ
        piece = reader.call
        if piece.nil? || piece.empty?
          @reader = nil
          return EOZ
        end
        @src = piece
        @pos = 1
        piece[0].to_i32
      end

      @[AlwaysInline]
      private def newline? : Bool
        @current == '\n'.ord || @current == '\r'.ord
      end

      private def save(c : Int32) : Nil
        if @blen == @buff.size
          nb = Bytes.new(@buff.size + (@buff.size >> 1))
          nb.copy_from(@buff.to_unsafe, @blen)
          @buff = nb
        end
        @buff.to_unsafe[@blen] = c.to_u8!
        @blen += 1
      end

      @[AlwaysInline]
      private def save_and_next : Nil
        save(@current)
        next_char
      end

      # Returns the unique string with the given contents ('luaX_newstring').
      def new_string(bytes : Bytes) : Str
        @strings[bytes]? || begin
          s = Str.new(bytes)
          @strings[s.to_slice] = s
        end
      end

      # Returns the printable form of *token* ('luaX_token2str').
      def token2str(token : Int32) : String
        if token < Tk::FIRST_RESERVED
          if Lexer.print?(token)
            "'#{token.chr}'"
          else
            "'<\\#{token}>'"
          end
        else
          s = Tk::NAMES[token - Tk::FIRST_RESERVED]
          token < Tk::EOS ? "'#{s}'" : s
        end
      end

      # Returns the text of *token* for error messages ('txtToken').
      private def txt_token(token : Int32) : String
        case token
        when Tk::NAME, Tk::STRING, Tk::FLT, Tk::INT
          buf = @buff[0, @blen]
          if nul = buf.index(0_u8)
            buf = buf[0, nul]
          end
          "'#{String.new(buf)}'"
        else
          token2str(token)
        end
      end

      # Returns *msg* prefixed with the chunk name and *line* ('luaG_addinfo').
      def add_info(msg : String, line : Int32) : String
        "#{ChunkId.format(@source)}:#{line}: #{msg}"
      end

      # Raises a syntax error with *msg* located at the current line, near *token* when non-zero ('lexerror').
      def lex_error(msg : String, token : Int32) : NoReturn
        msg = add_info(msg, @linenumber)
        msg = "#{msg} near #{txt_token(token)}" if token != 0
        raise SyntaxError.new(msg)
      end

      # Raises a syntax error with *msg* near the current token ('luaX_syntaxerror').
      def syntax_error(msg : String) : NoReturn
        lex_error(msg, @t.kind)
      end

      # Raises a semantic error at the last used token ('luaK_semerror').
      def sem_error(msg : String) : NoReturn
        @t = Token.new(0)
        @linenumber = @lastline
        syntax_error(msg)
      end

      # Skips a newline sequence and counts the line ('inclinenumber').
      private def inc_line_number : Nil
        old = @current
        next_char
        next_char if newline? && @current != old
        @linenumber += 1
        lex_error("chunk has too many lines", 0) if @linenumber >= Int32::MAX
      end

      private def check_next1(c : Char) : Bool
        if @current == c.ord
          next_char
          true
        else
          false
        end
      end

      private def check_next2(c1 : Char, c2 : Char) : Bool
        if @current == c1.ord || @current == c2.ord
          save_and_next
          true
        else
          false
        end
      end

      # Reads a numeral and returns its token ('read_numeral').
      private def read_numeral : Token
        exp1, exp2 = 'E', 'e'
        first = @current
        save_and_next
        if first == '0'.ord && check_next2('x', 'X')
          exp1, exp2 = 'P', 'p'
        end
        loop do
          if check_next2(exp1, exp2)
            check_next2('-', '+')
          elsif Lexer.xdigit?(@current) || @current == '.'.ord
            save_and_next
          else
            break
          end
        end
        save_and_next if Lexer.alpha?(@current)
        case n = Numbers.str_to_number(@buff[0, @blen])
        when Int64   then Token.new(Tk::INT, n)
        when Float64 then Token.new(Tk::FLT, n)
        else              lex_error("malformed number", Tk::FLT)
        end
      end

      # Reads a long bracket separator and returns its level, 1 for a lone bracket or 0 for a malformed one ('skip_sep').
      private def skip_sep : Int32
        count = 0
        s = @current
        save_and_next
        while @current == '='.ord
          save_and_next
          count += 1
        end
        @current == s ? count + 2 : (count == 0 ? 1 : 0)
      end

      # Reads a long string or comment; returns nil for comments ('read_long_string').
      private def read_long_string(seminfo : Bool, sep : Int32) : Str?
        line = @linenumber
        save_and_next
        inc_line_number if newline?
        loop do
          case @current
          when EOZ
            what = seminfo ? "string" : "comment"
            lex_error("unfinished long #{what} (starting at line #{line})", Tk::EOS)
          when ']'.ord
            if skip_sep == sep
              save_and_next
              break
            end
          when '\n'.ord, '\r'.ord
            save('\n'.ord)
            inc_line_number
            @blen = 0 unless seminfo
          else
            if seminfo
              save_and_next
            else
              next_char
            end
          end
        end
        new_string(@buff[sep, @blen - 2 * sep]) if seminfo
      end

      # Raises an escape error with *msg* unless *ok* ('esccheck').
      private def esc_check(ok : Bool, msg : String) : Nil
        return if ok
        save_and_next if @current != EOZ
        lex_error(msg, Tk::STRING)
      end

      # Reads a hexadecimal digit and returns its value ('gethexa').
      private def get_hexa : Int32
        save_and_next
        esc_check(Lexer.xdigit?(@current), "hexadecimal digit expected")
        Numbers.hex_value(@current.to_u8)
      end

      # Reads a hexadecimal escape and returns the byte ('readhexaesc').
      private def read_hexa_esc : Int32
        r = get_hexa
        r = (r << 4) + get_hexa
        @blen -= 2
        r
      end

      # Reads a UTF-8 escape and returns the code point ('readutf8esc').
      private def read_utf8_esc : UInt32
        i = 4
        save_and_next
        esc_check(@current == '{'.ord, "missing '{'")
        r = get_hexa.to_u32
        loop do
          save_and_next
          break unless Lexer.xdigit?(@current)
          i += 1
          esc_check(r <= (0x7FFFFFFF_u32 >> 4), "UTF-8 value too large")
          r = (r << 4) + Numbers.hex_value(@current.to_u8)
        end
        esc_check(@current == '}'.ord, "missing '}'")
        next_char
        @blen -= i
        r
      end

      # Reads a decimal escape and returns the byte ('readdecesc').
      private def read_dec_esc : Int32
        r = 0
        i = 0
        while i < 3 && Lexer.digit?(@current)
          r = 10 * r + @current - '0'.ord
          save_and_next
          i += 1
        end
        esc_check(r <= 255, "decimal escape too large")
        @blen -= i
        r
      end

      # Reads a short string delimited by *del* and returns its contents ('read_string').
      private def read_string(del : Int32) : Str
        save_and_next
        while @current != del
          case @current
          when EOZ
            lex_error("unfinished string", Tk::EOS)
          when '\n'.ord, '\r'.ord
            lex_error("unfinished string", Tk::STRING)
          when '\\'.ord
            save_and_next
            c = -1
            read = true
            case @current
            when 'a'.ord then c = 0x07
            when 'b'.ord then c = 0x08
            when 'f'.ord then c = 0x0c
            when 'n'.ord then c = 0x0a
            when 'r'.ord then c = 0x0d
            when 't'.ord then c = 0x09
            when 'v'.ord then c = 0x0b
            when 'x'.ord then c = read_hexa_esc
            when 'u'.ord
              Numbers.utf8_escape(read_utf8_esc).each { |b| save(b.to_i32) }
              next
            when '\n'.ord, '\r'.ord
              inc_line_number
              c = '\n'.ord
              read = false
            when '\\'.ord, '"'.ord, '\''.ord
              c = @current
            when EOZ
              next
            when 'z'.ord
              @blen -= 1
              next_char
              while Lexer.space?(@current)
                if newline?
                  inc_line_number
                else
                  next_char
                end
              end
              next
            else
              esc_check(Lexer.digit?(@current), "invalid escape sequence")
              c = read_dec_esc
              read = false
            end
            next_char if read
            @blen -= 1
            save(c)
          else
            save_and_next
          end
        end
        save_and_next
        new_string(@buff[1, @blen - 2])
      end

      # Reads the next token ('llex').
      private def llex : Token
        @blen = 0
        loop do
          case c = @current
          when '\n'.ord, '\r'.ord
            inc_line_number
          when ' '.ord, '\f'.ord, '\t'.ord, '\v'.ord
            next_char
          when '-'.ord
            next_char
            return Token.new('-'.ord) if @current != '-'.ord
            next_char
            if @current == '['.ord
              sep = skip_sep
              @blen = 0
              if sep >= 2
                read_long_string(false, sep)
                @blen = 0
                next
              end
            end
            while !newline? && @current != EOZ
              next_char
            end
          when '['.ord
            sep = skip_sep
            if sep >= 2
              return Token.new(Tk::STRING, read_long_string(true, sep))
            elsif sep == 0
              lex_error("invalid long string delimiter", Tk::STRING)
            end
            return Token.new('['.ord)
          when '='.ord
            next_char
            return Token.new(check_next1('=') ? Tk::EQ : '='.ord)
          when '<'.ord
            next_char
            return Token.new(Tk::LE) if check_next1('=')
            return Token.new(Tk::SHL) if check_next1('<')
            return Token.new('<'.ord)
          when '>'.ord
            next_char
            return Token.new(Tk::GE) if check_next1('=')
            return Token.new(Tk::SHR) if check_next1('>')
            return Token.new('>'.ord)
          when '/'.ord
            next_char
            return Token.new(check_next1('/') ? Tk::IDIV : '/'.ord)
          when '~'.ord
            next_char
            return Token.new(check_next1('=') ? Tk::NE : '~'.ord)
          when ':'.ord
            next_char
            return Token.new(check_next1(':') ? Tk::DBCOLON : ':'.ord)
          when '"'.ord, '\''.ord
            return Token.new(Tk::STRING, read_string(c))
          when '.'.ord
            save_and_next
            if check_next1('.')
              return Token.new(check_next1('.') ? Tk::DOTS : Tk::CONCAT)
            elsif !Lexer.digit?(@current)
              return Token.new('.'.ord)
            else
              return read_numeral
            end
          when '0'.ord..'9'.ord
            return read_numeral
          when EOZ
            return Token.new(Tk::EOS)
          else
            if Lexer.alpha?(c)
              loop do
                save_and_next
                break unless Lexer.alnum?(@current)
              end
              word = @buff[0, @blen]
              if (r = Tk::RESERVED[word]?)
                return Token.new(r)
              end
              return Token.new(Tk::NAME, new_string(word))
            else
              next_char
              return Token.new(c)
            end
          end
        end
      end

      # Reads the next token ('luaX_next').
      def next : Nil
        @lastline = @linenumber
        if @lookahead.kind != Tk::EOS
          @t = @lookahead
          @lookahead = Token.new(Tk::EOS)
        else
          @t = llex
        end
      end

      # Reads and returns the kind of the token after the current one ('luaX_lookahead').
      def lookahead : Int32
        @lookahead = llex
        @lookahead.kind
      end
    end
  end
end
