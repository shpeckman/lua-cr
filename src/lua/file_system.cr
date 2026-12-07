module Lua
  # Files Lua code may use: `io.open`, `io.lines`, `io.input`, `io.output`,
  # `io.tmpfile`, `os.remove`, `os.rename`, `os.tmpname`, `dofile` and
  # `loadfile` reach files only through the file system of the state
  # (`State#file_system=`).
  #
  # ```
  # lua.file_system = Lua::FileSystem::Host.new("data", read_only: true)
  # lua.eval("return io.open('config.txt'):read('a')")
  # ```
  #
  # Methods signal failure by raising `IO::Error`, usually a `File::Error`;
  # Lua code gets `nil`, the message of its `os_error` and the error number,
  # as from the C library. Any other exception becomes a Lua error.
  abstract class FileSystem
    # Opens the file *path* with *mode*: `"r"`, `"w"`, `"a"`, `"r+"`, `"w+"`
    # or `"a+"`, as `fopen` in C.
    abstract def open(path : String, mode : String) : IO

    # Removes the file or empty directory *path*.
    abstract def remove(path : String) : Nil

    # Renames the file *from* to *to*, replacing *to*.
    abstract def rename(from : String, to : String) : Nil

    # Creates an empty file with a new name and returns the name.
    abstract def tmpname : String

    # Raises the `File::Error` of *errno* for *path*.
    protected def self.fail(errno : Errno, path : String) : NoReturn
      raise ::File::Error.from_os_error(nil, errno, file: path)
    end

    # The files of the host, optionally confined to a directory.
    #
    # Without a *root*, paths are used as given, relative to the working
    # directory of the process, and `os.tmpname` creates files in
    # `Dir.tempdir`. With a *root*, every path is relative to it: `"/"`
    # names the root, `".."` stops there, symbolic links leading outside
    # are refused, and temporary files are created in the root. With
    # *read_only*, opening for writing, `os.remove`, `os.rename` and
    # `os.tmpname` fail.
    class Host < FileSystem
      private TMP_PREFIX = "lua_"

      @root : String?

      def initialize(root : String | Path? = nil, *, @read_only : Bool = false)
        @root = root.try { |r| File.realpath(r.to_s) }
      end

      def open(path : String, mode : String) : IO
        check_writable(path) unless mode == "r"
        File.new(resolve(path), mode)
      end

      def remove(path : String) : Nil
        check_writable(path)
        full = resolve(path)
        if File.directory?(full) && !File.symlink?(full)
          Dir.delete(full)
        else
          File.delete(full)
        end
      end

      def rename(from : String, to : String) : Nil
        check_writable(from)
        File.rename(resolve(from), resolve(to))
      end

      def tmpname : String
        check_writable(TMP_PREFIX)
        root = @root
        file = File.tempfile(TMP_PREFIX, nil, dir: root || Dir.tempdir)
        file.close
        root ? "/#{File.basename(file.path)}" : file.path
      end

      private def check_writable(path : String) : Nil
        FileSystem.fail(Errno::EROFS, path) if @read_only
      end

      # Returns the host path of *path*, raising when it leads outside the
      # root.
      private def resolve(path : String) : String
        root = @root || return path
        full = File.join(root, Path.posix("/", path).normalize.to_s)
        parent = File.dirname(full)
        real = if File.info?(full, follow_symlinks: false)
                 File.realpath(full) rescue FileSystem.fail(Errno::EACCES, path)
               elsif File.directory?(parent)
                 File.join(File.realpath(parent), File.basename(full))
               else
                 return full
               end
        FileSystem.fail(Errno::EACCES, path) unless real == root || real.starts_with?(File.join(root, ""))
        real
      end
    end

    # Files held in memory, without directories: a path names a file
    # directly, and `"a"`, `"/a"` and `"./a"` name the same file.
    #
    # ```
    # fs = Lua::FileSystem::Memory.new({"config.lua" => "return 42"})
    # lua.file_system = fs
    # lua.eval("io.open('out.txt', 'w'):write('hi'):close()")
    # fs["out.txt"]? # => Bytes[104, 105]
    # ```
    class Memory < FileSystem
      private TMP_PREFIX = "/tmp/lua_"

      @files = {} of String => Data
      @tmp_count = 0

      # Creates a file system holding *files*, by path.
      def initialize(files : Hash(String, String) | Hash(String, Bytes) = {} of String => Bytes)
        files.each { |path, content| self[path] = content }
      end

      # Returns the contents of the file *path*, or `nil` when there is none.
      def []?(path : String) : Bytes?
        @files[Memory.key(path)]?.try &.to_slice.dup
      end

      # Sets the contents of the file *path*, creating it when needed.
      def []=(path : String, content : String | Bytes) : String | Bytes
        data = Data.new
        data.write_at(0, content.to_slice)
        @files[Memory.key(path)] = data
        content
      end

      def open(path : String, mode : String) : IO
        key = Memory.key(path)
        data = @files[key]?
        case mode[0]
        when 'r'
          data ||= FileSystem.fail(Errno::ENOENT, path)
        when 'w'
          data ||= (@files[key] = Data.new)
          data.truncate
        else
          data ||= (@files[key] = Data.new)
        end
        update = mode.includes?('+')
        Handle.new(data, readable: mode[0] == 'r' || update, writable: mode[0] != 'r' || update, append: mode[0] == 'a')
      end

      def remove(path : String) : Nil
        @files.delete(Memory.key(path)) || FileSystem.fail(Errno::ENOENT, path)
      end

      def rename(from : String, to : String) : Nil
        data = @files.delete(Memory.key(from)) || FileSystem.fail(Errno::ENOENT, from)
        @files[Memory.key(to)] = data
      end

      def tmpname : String
        loop do
          name = "#{TMP_PREFIX}#{@tmp_count += 1}"
          next if @files.has_key?(name)
          @files[name] = Data.new
          return name
        end
      end

      protected def self.key(path : String) : String
        Path.posix("/", path).normalize.to_s
      end

      # The contents of a file, shared by its open handles.
      private class Data
        @buffer = Bytes.empty
        getter size = 0

        def to_slice : Bytes
          @buffer[0, @size]
        end

        def truncate : Nil
          @size = 0
        end

        def read_at(pos : Int64, slice : Bytes) : Int32
          return 0 if pos >= @size
          n = Math.min(slice.size, @size - pos.to_i32)
          slice.copy_from(@buffer[pos.to_i32, n])
          n
        end

        def write_at(pos : Int64, slice : Bytes) : Nil
          stop = pos.to_i32 + slice.size
          if stop > @buffer.size
            buffer = Bytes.new(Math.max(stop, @buffer.size * 2))
            buffer.copy_from(@buffer[0, @size])
            @buffer = buffer
          end
          @buffer[@size, pos.to_i32 - @size].fill(0_u8) if pos > @size
          slice.copy_to(@buffer + pos.to_i32)
          @size = stop if stop > @size
        end
      end

      # An open file of a `Memory` file system, with its own position.
      private class Handle < IO
        getter pos = 0_i64
        @closed = false

        def initialize(@data : Data, *, @readable : Bool, @writable : Bool, @append : Bool)
        end

        def read(slice : Bytes) : Int32
          check_open
          raise IO::Error.from_os_error(nil, Errno::EBADF) unless @readable
          n = @data.read_at(@pos, slice)
          @pos += n
          n
        end

        def write(slice : Bytes) : Nil
          check_open
          raise IO::Error.from_os_error(nil, Errno::EBADF) unless @writable
          @pos = @data.size.to_i64 if @append
          @data.write_at(@pos, slice)
          @pos += slice.size
        end

        def seek(offset, whence : IO::Seek = IO::Seek::Set) : self
          check_open
          base = case whence
                 in .set?     then 0_i64
                 in .current? then @pos
                 in .end?     then @data.size.to_i64
                 end
          target = base + offset
          raise IO::Error.from_os_error(nil, Errno::EINVAL) if target < 0
          @pos = target
          self
        end

        def close : Nil
          @closed = true
        end

        def closed? : Bool
          @closed
        end
      end
    end

    # Returns the file system that refuses every access, used by a state
    # without one.
    protected def self.none : FileSystem
      None::INSTANCE
    end

    # Refuses every access.
    private class None < FileSystem
      INSTANCE = new

      def open(path : String, mode : String) : IO
        FileSystem.fail(Errno::EACCES, path)
      end

      def remove(path : String) : Nil
        FileSystem.fail(Errno::EACCES, path)
      end

      def rename(from : String, to : String) : Nil
        FileSystem.fail(Errno::EACCES, from)
      end

      def tmpname : String
        FileSystem.fail(Errno::EACCES, "")
      end
    end
  end
end
