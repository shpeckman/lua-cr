module Lua
  private module Compiler
    # Left and right priorities of each binary operator ('priority').
    PRIORITY = {
      {10, 10}, {10, 10},     # '+' '-'
      {11, 11}, {11, 11},     # '*' '%'
      {14, 13},               # '^' (right associative)
      {11, 11}, {11, 11},     # '/' '//'
      {6, 6}, {4, 4}, {5, 5}, # '&' '|' '~'
      {7, 7}, {7, 7},         # '<<' '>>'
      {9, 8},                 # '..' (right associative)
      {3, 3}, {3, 3}, {3, 3}, # '==' '<' '<='
      {3, 3}, {3, 3}, {3, 3}, # '~=' '>' '>='
      {2, 2}, {1, 1},         # 'and' 'or'
    }
    # Priority of unary operators ('UNARY_PRIORITY').
    UNARY_PRIORITY = 12
    # Maximum number of items in a table constructor ('MAX_CNST').
    MAX_CNST = Int32::MAX // 2
    # Limit of the dynamic arrays sized by a C short ('SHRT_MAX').
    SHRT_MAX = 32767

    # State of a table constructor ('ConsControl').
    class ConsControl
      # Last list item read.
      getter v = ExpDesc.new
      # Table descriptor.
      getter t : ExpDesc
      property nh = 0
      property na = 0
      property tostore = 0
      property maxtostore = 0

      def initialize(@t : ExpDesc)
      end
    end

    # Left-hand side of a multiple assignment ('LHS_assign').
    class LhsAssign
      getter prev : LhsAssign?
      getter v = ExpDesc.new

      def initialize(@prev : LhsAssign?)
      end
    end

    # Recursive-descent parser generating code on the fly (lparser.c).
    class Parser
      @fs : FuncState? = nil

      # Nested syntactical constructs count as C calls of *co* ('nCcalls').
      def initialize(@ls : Lexer, @co : Coroutine)
      end

      # Returns the main function of the chunk ('luaY_parser'), loaded while
      # *co* runs.
      def self.parse(source : Bytes, chunkname : Str, co : Coroutine, reader : Proc(Bytes?)? = nil) : Proto
        new(Lexer.new(source, chunkname, Dyndata.new, reader), co).main_func
      end

      private def fs : FuncState
        @fs.as(FuncState)
      end

      @[AlwaysInline]
      private def tok : Int32
        @ls.t.kind
      end

      # Raises the error for a missing *token* ('error_expected').
      private def error_expected(token : Int32) : NoReturn
        @ls.syntax_error("#{@ls.token2str(token)} expected")
      end

      # Skips the current token when it is *c*; returns whether it did ('testnext').
      private def test_next(c : Int32) : Bool
        if tok == c
          @ls.next
          true
        else
          false
        end
      end

      # Raises an error unless the current token is *c* ('check').
      private def check(c : Int32) : Nil
        error_expected(c) if tok != c
      end

      # Skips the current token, which must be *c* ('checknext').
      private def check_next(c : Int32) : Nil
        check(c)
        @ls.next
      end

      # Skips token *what*, which closes *who* opened at line *where* ('check_match').
      private def check_match(what : Int32, who : Int32, where : Int32) : Nil
        return if test_next(what)
        if where == @ls.linenumber
          error_expected(what)
        else
          @ls.syntax_error("#{@ls.token2str(what)} expected (to close #{@ls.token2str(who)} at line #{where})")
        end
      end

      # Skips a name and returns it ('str_checkname').
      private def str_checkname : Str
        check(Tk::NAME)
        ts = @ls.t.sem.as(Str)
        @ls.next
        ts
      end

      # Skips a name and returns it as a string constant expression ('codename').
      private def code_name : ExpDesc
        ExpDesc.new.init_string(str_checkname)
      end

      # Enters a nested syntactical construct, enforcing the nesting limit ('enterlevel').
      private def enter_level : Nil
        @co.n_ccalls += 1
        raise SyntaxError.new("C stack overflow") if @co.c_calls >= MAXCCALLS
      end

      # Leaves a nested syntactical construct ('leavelevel').
      private def leave_level : Nil
        @co.n_ccalls -= 1
      end

      # Registers local variable *varname* for debug information and returns its index ('registerlocalvar').
      private def register_local_var(fs : FuncState, varname : Str) : Int32
        locvars = fs.f.locvars
        Compiler.check_grow(locvars.size, SHRT_MAX, "local variables")
        locvars << LocVar.new(varname, fs.pc)
        locvars.size - 1
      end

      # Declares a variable of *kind* and returns its index in the function ('new_varkind').
      private def new_varkind(name : Str?, kind : UInt8) : Int32
        actvar = @ls.dyd.actvar
        Compiler.check_grow(actvar.size + 1, SHRT_MAX, "variable declarations")
        actvar << Vardesc.new(name, kind)
        actvar.size - 1 - fs.firstlocal
      end

      # Declares a regular local variable and returns its index in the function ('new_localvar').
      private def new_localvar(name : Str) : Int32
        new_varkind(name, VarKind::REG)
      end

      # Declares a regular local variable named by a literal ('new_localvarliteral').
      private def new_localvar(name : String) : Int32
        new_localvar(@ls.new_string(name.to_slice))
      end

      # Returns the debug information of variable *vidx*, when it lives in a register ('localdebuginfo').
      private def local_debug_info(fs : FuncState, vidx : Int32) : LocVar?
        vd = fs.var_desc(vidx)
        fs.f.locvars[vd.pidx] if vd.in_reg?
      end

      # Turns *e* into a reference to local variable *vidx* ('init_var').
      private def init_var(fs : FuncState, e : ExpDesc, vidx : Int32) : Nil
        e.f = e.t = NO_JUMP
        e.k = ExpKind::VLOCAL
        e.var_vidx = vidx
        e.var_ridx = fs.var_desc(vidx).ridx
      end

      # Raises an error when *e* is a read-only variable ('check_readonly').
      private def check_readonly(e : ExpDesc) : Nil
        fs = self.fs
        varname = nil
        case e.k
        when .vconst?
          varname = @ls.dyd.actvar[e.info].name
        when .vlocal?, .vvargvar?
          vd = fs.var_desc(e.var_vidx)
          varname = vd.name if vd.kind != VarKind::REG
        when .vupval?
          up = fs.f.upvalues[e.info]
          varname = up.name if up.kind != VarKind::REG
        when .vvargind?, .vindexup?, .vindexstr?, .vindexed?
          if e.k.vvargind?
            fs.f.flag |= ProtoFlag::VATAB
            e.k = ExpKind::VINDEXED
          end
          varname = fs.f.k[e.ind_keystr].as(Str) if e.ind_ro?
        else
          return
        end
        @ls.sem_error("attempt to assign to const variable '#{varname}'") if varname
      end

      # Activates the last *nvars* declared variables ('adjustlocalvars').
      private def adjust_local_vars(nvars : Int32) : Nil
        fs = self.fs
        reglevel = fs.nvarstack
        nvars.times do
          vidx = fs.nactvar
          fs.nactvar += 1
          var = fs.var_desc(vidx)
          var.ridx = reglevel
          reglevel += 1
          var.pidx = register_local_var(fs, var.name.as(Str))
          fs.check_limit(reglevel, MAXVARS, "local variables")
        end
      end

      # Closes the scope of the variables above *tolevel* ('removevars').
      private def remove_vars(fs : FuncState, tolevel : Int32) : Nil
        n = fs.nactvar - tolevel
        while fs.nactvar > tolevel
          fs.nactvar -= 1
          if var = local_debug_info(fs, fs.nactvar)
            var.endpc = fs.pc
          end
        end
        @ls.dyd.actvar.pop(n)
      end

      # Returns the index of upvalue *name*, or -1 ('searchupvalue').
      private def search_upvalue(fs : FuncState, name : Str) : Int32
        fs.f.upvalues.index { |up| up.name == name } || -1
      end

      # Appends upvalue *up* and returns its index ('allocupvalue').
      private def alloc_upvalue(fs : FuncState, up : UpvalDesc) : Int32
        upvalues = fs.f.upvalues
        fs.check_limit(upvalues.size + 1, MAXUPVAL, "upvalues")
        upvalues << up
        upvalues.size - 1
      end

      # Creates an upvalue for *v* of the enclosing function and returns its index ('newupvalue').
      private def new_upvalue(fs : FuncState, name : Str, v : ExpDesc) : Int32
        prev = fs.prev.as(FuncState)
        up = if v.k.vlocal?
               UpvalDesc.new(name, true, v.var_ridx.to_u8, prev.var_desc(v.var_vidx).kind)
             else
               UpvalDesc.new(name, false, v.info.to_u8, prev.f.upvalues[v.info].kind)
             end
        alloc_upvalue(fs, up)
      end

      # Looks for an active variable named *n*; returns its expression kind or -1 ('searchvar').
      private def search_var(fs : FuncState, n : Str, var : ExpDesc) : Int32
        i = fs.nactvar - 1
        while i >= 0
          vd = fs.var_desc(i)
          if vd.global?
            if (vname = vd.name).nil?
              var.info = fs.firstlocal + i if var.info < 0
            elsif n == vname
              var.init(ExpKind::VGLOBAL, fs.firstlocal + i)
              return ExpKind::VGLOBAL.value.to_i32
            elsif var.info == -1
              var.info = -2
            end
          elsif vd.name == n
            if vd.kind == VarKind::CTC
              var.init(ExpKind::VCONST, fs.firstlocal + i)
            else
              init_var(fs, var, i)
              var.k = ExpKind::VVARGVAR if vd.kind == VarKind::VAVAR
            end
            return var.k.value.to_i32
          end
          i -= 1
        end
        -1
      end

      # Marks the block declaring variable *level* as having an upvalue ('markupval').
      private def mark_upval(fs : FuncState, level : Int32) : Nil
        bl = fs.block
        while bl.nactvar > level
          bl = bl.previous.as(BlockCnt)
        end
        bl.upval = true
        fs.needclose = true
      end

      # Marks the current block as having a to-be-closed variable ('marktobeclosed').
      private def mark_to_be_closed(fs : FuncState) : Nil
        bl = fs.block
        bl.upval = true
        bl.insidetbc = true
        fs.needclose = true
      end

      # Resolves name *n* into *var* as a local, an upvalue or a global ('singlevaraux').
      private def single_var_aux(fs : FuncState, n : Str, var : ExpDesc, base : Bool) : Nil
        if search_var(fs, n, var) >= 0
          unless base
            fs.vapar2local(var) if var.k.vvargvar?
            mark_upval(fs, var.var_vidx) if var.k.vlocal?
          end
        else
          idx = search_upvalue(fs, n)
          if idx < 0
            if prev = fs.prev
              single_var_aux(prev, n, var, false)
            end
            return unless var.k.vlocal? || var.k.vupval?
            idx = new_upvalue(fs, n, var)
          end
          var.init(ExpKind::VUPVAL, idx)
        end
      end

      # Turns *var* into the access to global *varname* through `_ENV` ('buildglobal').
      private def build_global(varname : Str, var : ExpDesc) : Nil
        fs = self.fs
        var.init(ExpKind::VGLOBAL, -1)
        single_var_aux(fs, @ls.envn, var, true)
        if var.k.vglobal?
          @ls.sem_error("_ENV is global when accessing variable '#{varname}'")
        end
        fs.exp2anyregup(var)
        fs.indexed(var, ExpDesc.new.init_string(varname))
      end

      # Resolves *varname* into *var*, checking global declarations ('buildvar').
      private def build_var(varname : Str, var : ExpDesc) : Nil
        var.init(ExpKind::VGLOBAL, -1)
        single_var_aux(fs, varname, var, true)
        if var.k.vglobal?
          info = var.info
          @ls.sem_error("variable '#{varname}' not declared") if info == -2
          build_global(varname, var)
          var.ind_ro = true if info != -1 && @ls.dyd.actvar[info].kind == VarKind::GCONST
        end
      end

      # Parses a variable name into *var* ('singlevar').
      private def single_var(var : ExpDesc) : Nil
        build_var(str_checkname, var)
      end

      # Adjusts the *nexps* values ending with *e* to *nvars* values ('adjust_assign').
      private def adjust_assign(nvars : Int32, nexps : Int32, e : ExpDesc) : Nil
        fs = self.fs
        needed = nvars - nexps
        fs.check_stack(needed)
        if e.k.multret?
          fs.set_returns(e, Math.max(needed + 1, 0))
        else
          fs.exp2nextreg(e) unless e.k.vvoid?
          fs.code_nil(fs.freereg, needed) if needed > 0
        end
        if needed > 0
          fs.reserve_regs(needed)
        else
          fs.freereg += needed
        end
      end

      # Raises the error for goto *gt* jumping into the scope of a local ('jumpscopeerror').
      private def jump_scope_error(gt : Labeldesc) : NoReturn
        tsname = fs.var_desc(gt.nactvar).name
        varname = tsname ? tsname.to_s : "*"
        @ls.sem_error("<goto #{gt.name}> at line #{gt.line} jumps into the scope of '#{varname}'")
      end

      # Resolves pending goto *g* to *label*, closing upvalues when needed ('closegoto').
      private def close_goto(g : Int32, label : Labeldesc, bup : Bool) : Nil
        fs = self.fs
        gl = @ls.dyd.gt
        gt = gl[g]
        jump_scope_error(gt) if gt.nactvar < label.nactvar
        if gt.close? || (label.nactvar < gt.nactvar && bup)
          stklevel = fs.reg_level(label.nactvar)
          code = fs.f.code
          code[gt.pc + 1] = code[gt.pc]
          code[gt.pc] = Instr.abck(OpCode::CLOSE, stklevel, 0, 0, 0)
          gt.pc += 1
        end
        fs.patch_list(gt.pc, label.pc)
        gl.delete_at(g)
      end

      # Returns the label named *name* from index *ilb* on, if any ('findlabel').
      private def find_label(name : Str, ilb : Int32) : Labeldesc?
        labels = @ls.dyd.label
        while ilb < labels.size
          lb = labels[ilb]
          return lb if lb.name == name
          ilb += 1
        end
        nil
      end

      # Appends a label or goto entry to *l* and returns it ('newlabelentry').
      private def new_label_entry(l : Array(Labeldesc), name : Str, line : Int32, pc : Int32) : Labeldesc
        Compiler.check_grow(l.size, SHRT_MAX, "labels/gotos")
        lb = Labeldesc.new(name, line, fs.nactvar, pc)
        l << lb
        lb
      end

      # Codes a pending goto to label *name* ('newgotoentry').
      private def new_goto_entry(name : Str, line : Int32) : Nil
        fs = self.fs
        pc = fs.jump
        fs.code_abc(OpCode::CLOSE, 0, 1, 0)
        new_label_entry(@ls.dyd.gt, name, line, pc)
      end

      # Creates label *name* at the current pc ('createlabel').
      private def create_label(name : Str, line : Int32, last : Bool) : Nil
        fs = self.fs
        lb = new_label_entry(@ls.dyd.label, name, line, fs.get_label)
        lb.nactvar = fs.block.nactvar if last
      end

      # Resolves the pending gotos of block *bl* or moves them to the enclosing block ('solvegotos').
      private def solve_gotos(fs : FuncState, bl : BlockCnt) : Nil
        gl = @ls.dyd.gt
        outlevel = fs.reg_level(bl.nactvar)
        igt = bl.firstgoto
        while igt < gl.size
          gt = gl[igt]
          if lb = find_label(gt.name, bl.firstlabel)
            close_goto(igt, lb, bl.upval?)
          else
            gt.close = true if bl.upval? && fs.reg_level(gt.nactvar) > outlevel
            gt.nactvar = bl.nactvar
            igt += 1
          end
        end
        labels = @ls.dyd.label
        labels.truncate(0, bl.firstlabel)
      end

      # Opens a new block and returns it ('enterblock').
      private def enter_block(fs : FuncState, isloop : UInt8) : BlockCnt
        prev = fs.bl
        bl = BlockCnt.new(prev, @ls.dyd.label.size, @ls.dyd.gt.size, fs.nactvar, isloop,
          !prev.nil? && prev.insidetbc?)
        fs.bl = bl
      end

      # Raises the error for goto *gt* without a visible label ('undefgoto').
      private def undef_goto(gt : Labeldesc) : NoReturn
        @ls.sem_error("no visible label '#{gt.name}' for <goto> at line #{gt.line}")
      end

      # Closes the current block ('leaveblock').
      private def leave_block(fs : FuncState) : Nil
        bl = fs.block
        stklevel = fs.reg_level(bl.nactvar)
        fs.code_abc(OpCode::CLOSE, stklevel, 0, 0) if bl.previous && bl.upval?
        fs.freereg = stklevel
        remove_vars(fs, bl.nactvar)
        create_label(@ls.brkn, 0, false) if bl.isloop == 2
        solve_gotos(fs, bl)
        if bl.previous.nil? && bl.firstgoto < @ls.dyd.gt.size
          undef_goto(@ls.dyd.gt[bl.firstgoto])
        end
        fs.bl = bl.previous
      end

      # Appends a new nested prototype and returns it ('addprototype').
      private def add_prototype : Proto
        f = fs.f
        Compiler.check_grow(f.p.size, Instr::MAXARG_BX, "functions")
        clp = Proto.new
        f.p << clp
        clp
      end

      # Codes the creation of the last nested closure into *v* ('codeclosure').
      private def code_closure(v : ExpDesc) : Nil
        fs = self.fs.prev.as(FuncState)
        v.init(ExpKind::VRELOC, fs.code_abx(OpCode::CLOSURE, 0, fs.f.p.size - 1))
        fs.exp2nextreg(v)
      end

      # Starts the compilation of function *f* and returns its state ('open_func').
      private def open_func(f : Proto) : FuncState
        fs = FuncState.new(f, @fs, @ls)
        @fs = fs
        enter_block(fs, 0)
        fs
      end

      # Finishes the compilation of the current function ('close_func').
      private def close_func : Nil
        fs = self.fs
        fs.ret(fs.nvarstack, 0)
        leave_block(fs)
        fs.finish
        @fs = fs.prev
      end

      # Returns whether the current token ends a block ('block_follow').
      private def block_follow(withuntil : Bool) : Bool
        case tok
        when Tk::ELSE, Tk::ELSEIF, Tk::END, Tk::EOS then true
        when Tk::UNTIL                              then withuntil
        else                                             false
        end
      end

      # Parses a list of statements ('statlist').
      private def stat_list : Nil
        until block_follow(true)
          if tok == Tk::RETURN
            statement
            return
          end
          statement
        end
      end

      # Parses a field selection `.name` or `:name` applied to *v* ('fieldsel').
      private def field_sel(v : ExpDesc) : Nil
        fs = self.fs
        fs.exp2anyregup(v)
        @ls.next
        fs.indexed(v, code_name)
      end

      # Parses an index `[exp]` into *v* ('yindex').
      private def y_index(v : ExpDesc) : Nil
        @ls.next
        expr(v)
        fs.exp2val(v)
        check_next(']'.ord)
      end

      # Parses a record field of a constructor ('recfield').
      private def rec_field(cc : ConsControl) : Nil
        fs = self.fs
        reg = fs.freereg
        if tok == Tk::NAME
          key = code_name
        else
          key = ExpDesc.new
          y_index(key)
        end
        cc.nh += 1
        check_next('='.ord)
        tab = cc.t.dup
        fs.indexed(tab, key)
        val = ExpDesc.new
        expr(val)
        fs.store_var(tab, val)
        fs.freereg = reg
      end

      # Stores the pending list item of a constructor, flushing items when needed ('closelistfield').
      private def close_list_field(fs : FuncState, cc : ConsControl) : Nil
        fs.exp2nextreg(cc.v)
        cc.v.k = ExpKind::VVOID
        if cc.tostore >= cc.maxtostore
          fs.set_list(cc.t.info, cc.na, cc.tostore)
          cc.na += cc.tostore
          cc.tostore = 0
        end
      end

      # Stores the last list items of a constructor ('lastlistfield').
      private def last_list_field(fs : FuncState, cc : ConsControl) : Nil
        return if cc.tostore == 0
        if cc.v.k.multret?
          fs.set_multret(cc.v)
          fs.set_list(cc.t.info, cc.na, MULTRET)
          cc.na -= 1
        else
          fs.exp2nextreg(cc.v) unless cc.v.k.vvoid?
          fs.set_list(cc.t.info, cc.na, cc.tostore)
        end
        cc.na += cc.tostore
      end

      # Parses a list item of a constructor ('listfield').
      private def list_field(cc : ConsControl) : Nil
        expr(cc.v)
        cc.tostore += 1
      end

      # Parses a field of a constructor ('field').
      private def field(cc : ConsControl) : Nil
        case tok
        when Tk::NAME
          if @ls.lookahead != '='.ord
            list_field(cc)
          else
            rec_field(cc)
          end
        when '['.ord
          rec_field(cc)
        else
          list_field(cc)
        end
      end

      # Returns the number of list items to buffer before a SETLIST ('maxtostore').
      private def max_to_store(fs : FuncState) : Int32
        numfreeregs = MAX_FSTACK - fs.freereg
        if numfreeregs >= 160
          numfreeregs // 5
        elsif numfreeregs >= 80
          10
        else
          1
        end
      end

      # Parses a table constructor into *t* ('constructor').
      private def constructor(t : ExpDesc) : Nil
        fs = self.fs
        line = @ls.linenumber
        pc = fs.code_vabck(OpCode::NEWTABLE, 0, 0, 0, 0)
        fs.code(0_u32)
        cc = ConsControl.new(t)
        t.init(ExpKind::VNONRELOC, fs.freereg)
        fs.reserve_regs(1)
        cc.v.init(ExpKind::VVOID, 0)
        check_next('{'.ord)
        cc.maxtostore = max_to_store(fs)
        loop do
          break if tok == '}'.ord
          close_list_field(fs, cc) unless cc.v.k.vvoid?
          field(cc)
          fs.check_limit(cc.tostore + cc.na + cc.nh, MAX_CNST, "items in a constructor")
          break unless test_next(','.ord) || test_next(';'.ord)
        end
        check_match('}'.ord, '{'.ord, line)
        last_list_field(fs, cc)
        fs.set_table_size(pc, t.info, cc.na, cc.nh)
      end

      # Marks the function as vararg and codes its VARARGPREP ('setvararg').
      private def set_vararg(fs : FuncState) : Nil
        fs.f.flag |= ProtoFlag::VAHID
        fs.code_abc(OpCode::VARARGPREP, 0, 0, 0)
      end

      # Parses a parameter list ('parlist').
      private def par_list : Nil
        fs = self.fs
        f = fs.f
        nparams = 0
        varargk = false
        if tok != ')'.ord
          loop do
            case tok
            when Tk::NAME
              new_localvar(str_checkname)
              nparams += 1
            when Tk::DOTS
              varargk = true
              @ls.next
              if tok == Tk::NAME
                new_varkind(str_checkname, VarKind::VAVAR)
              else
                new_localvar("(vararg table)")
              end
            else
              @ls.syntax_error("<name> or '...' expected")
            end
            break if varargk || !test_next(','.ord)
          end
        end
        adjust_local_vars(nparams)
        f.numparams = fs.nactvar.to_u8
        if varargk
          set_vararg(fs)
          adjust_local_vars(1)
        end
        fs.reserve_regs(fs.nactvar)
      end

      # Parses a function body and codes its closure into *e* ('body').
      private def body(e : ExpDesc, ismethod : Bool, line : Int32) : Nil
        new_f = add_prototype
        new_f.linedefined = line
        open_func(new_f)
        check_next('('.ord)
        if ismethod
          new_localvar("self")
          adjust_local_vars(1)
        end
        par_list
        check_next(')'.ord)
        stat_list
        new_f.lastlinedefined = @ls.linenumber
        check_match(Tk::END, Tk::FUNCTION, line)
        code_closure(e)
        close_func
      end

      # Parses an expression list and returns its length ('explist').
      private def explist(v : ExpDesc) : Int32
        n = 1
        expr(v)
        while test_next(','.ord)
          fs.exp2nextreg(v)
          expr(v)
          n += 1
        end
        n
      end

      # Parses call arguments and codes the call of *f* ('funcargs').
      private def funcargs(f : ExpDesc) : Nil
        fs = self.fs
        args = ExpDesc.new
        line = @ls.linenumber
        case tok
        when '('.ord
          @ls.next
          if tok == ')'.ord
            args.k = ExpKind::VVOID
          else
            explist(args)
            fs.set_multret(args) if args.k.multret?
          end
          check_match(')'.ord, '('.ord, line)
        when '{'.ord
          constructor(args)
        when Tk::STRING
          args.init_string(@ls.t.sem.as(Str))
          @ls.next
        else
          @ls.syntax_error("function arguments expected")
        end
        base = f.info
        if args.k.multret?
          nparams = MULTRET
        else
          fs.exp2nextreg(args) unless args.k.vvoid?
          nparams = fs.freereg - (base + 1)
        end
        f.init(ExpKind::VCALL, fs.code_abc(OpCode::CALL, base, nparams + 1, 2))
        fs.fix_line(line)
        fs.freereg = base + 1
      end

      # Parses a name or a parenthesized expression ('primaryexp').
      private def primary_exp(v : ExpDesc) : Nil
        case tok
        when '('.ord
          line = @ls.linenumber
          @ls.next
          expr(v)
          check_match(')'.ord, '('.ord, line)
          fs.discharge_vars(v)
        when Tk::NAME
          single_var(v)
        else
          @ls.syntax_error("unexpected symbol")
        end
      end

      # Parses a primary expression with its suffixes ('suffixedexp').
      private def suffixed_exp(v : ExpDesc) : Nil
        fs = self.fs
        primary_exp(v)
        loop do
          case tok
          when '.'.ord
            field_sel(v)
          when '['.ord
            key = ExpDesc.new
            fs.exp2anyregup(v)
            y_index(key)
            fs.indexed(v, key)
          when ':'.ord
            @ls.next
            fs.code_self(v, code_name)
            funcargs(v)
          when '('.ord, Tk::STRING, '{'.ord
            fs.exp2nextreg(v)
            funcargs(v)
          else
            return
          end
        end
      end

      # Parses a simple expression ('simpleexp').
      private def simple_exp(v : ExpDesc) : Nil
        case tok
        when Tk::FLT
          v.init(ExpKind::VKFLT, 0)
          v.nval = @ls.t.sem.as(Float64)
        when Tk::INT
          v.init(ExpKind::VKINT, 0)
          v.ival = @ls.t.sem.as(Int64)
        when Tk::STRING
          v.init_string(@ls.t.sem.as(Str))
        when Tk::NIL
          v.init(ExpKind::VNIL, 0)
        when Tk::TRUE
          v.init(ExpKind::VTRUE, 0)
        when Tk::FALSE
          v.init(ExpKind::VFALSE, 0)
        when Tk::DOTS
          fs = self.fs
          @ls.syntax_error("cannot use '...' outside a vararg function") unless fs.f.vararg?
          v.init(ExpKind::VVARARG, fs.code_abc(OpCode::VARARG, 0, fs.f.numparams.to_i32, 1))
        when '{'.ord
          constructor(v)
          return
        when Tk::FUNCTION
          @ls.next
          body(v, false, @ls.linenumber)
          return
        else
          suffixed_exp(v)
          return
        end
        @ls.next
      end

      # Returns the unary operator of token *op* ('getunopr').
      def self.unopr(op : Int32) : UnOpr
        case op
        when Tk::NOT then UnOpr::NOT
        when '-'.ord then UnOpr::MINUS
        when '~'.ord then UnOpr::BNOT
        when '#'.ord then UnOpr::LEN
        else              UnOpr::NOUNOPR
        end
      end

      # Returns the binary operator of token *op* ('getbinopr').
      def self.binopr(op : Int32) : BinOpr
        case op
        when '+'.ord    then BinOpr::ADD
        when '-'.ord    then BinOpr::SUB
        when '*'.ord    then BinOpr::MUL
        when '%'.ord    then BinOpr::MOD
        when '^'.ord    then BinOpr::POW
        when '/'.ord    then BinOpr::DIV
        when Tk::IDIV   then BinOpr::IDIV
        when '&'.ord    then BinOpr::BAND
        when '|'.ord    then BinOpr::BOR
        when '~'.ord    then BinOpr::BXOR
        when Tk::SHL    then BinOpr::SHL
        when Tk::SHR    then BinOpr::SHR
        when Tk::CONCAT then BinOpr::CONCAT
        when Tk::NE     then BinOpr::NE
        when Tk::EQ     then BinOpr::EQ
        when '<'.ord    then BinOpr::LT
        when Tk::LE     then BinOpr::LE
        when '>'.ord    then BinOpr::GT
        when Tk::GE     then BinOpr::GE
        when Tk::AND    then BinOpr::AND
        when Tk::OR     then BinOpr::OR
        else                 BinOpr::NOBINOPR
        end
      end

      # Parses an expression whose binary operators bind tighter than *limit* ('subexpr').
      private def subexpr(v : ExpDesc, limit : Int32) : BinOpr
        enter_level
        uop = Parser.unopr(tok)
        if uop.nounopr?
          simple_exp(v)
        else
          line = @ls.linenumber
          @ls.next
          subexpr(v, UNARY_PRIORITY)
          fs.prefix(uop, v, line)
        end
        op = Parser.binopr(tok)
        while !op.nobinopr? && PRIORITY[op.value][0] > limit
          v2 = ExpDesc.new
          line = @ls.linenumber
          @ls.next
          fs.infix(op, v)
          nextop = subexpr(v2, PRIORITY[op.value][1])
          fs.posfix(op, v, v2, line)
          op = nextop
        end
        leave_level
        op
      end

      # Parses an expression ('expr').
      private def expr(v : ExpDesc) : Nil
        subexpr(v, 0)
      end

      # Parses a block ('block').
      private def block : Nil
        fs = self.fs
        enter_block(fs, 0)
        stat_list
        leave_block(fs)
      end

      # Copies a local or upvalue used as table or key by a previous assignment target before *v* overwrites it ('check_conflict').
      private def check_conflict(lh : LhsAssign?, v : ExpDesc) : Nil
        fs = self.fs
        extra = fs.freereg
        conflict = false
        while lh
          lv = lh.v
          if lv.k.indexed?
            if lv.k.vindexup?
              if v.k.vupval? && lv.ind_t == v.info
                conflict = true
                lv.k = ExpKind::VINDEXSTR
                lv.ind_t = extra
              end
            else
              if v.k.vlocal? && lv.ind_t == v.var_ridx
                conflict = true
                lv.ind_t = extra
              end
              if lv.k.vindexed? && v.k.vlocal? && lv.ind_idx == v.var_ridx
                conflict = true
                lv.ind_idx = extra
              end
            end
          end
          lh = lh.prev
        end
        return unless conflict
        if v.k.vlocal?
          fs.code_abc(OpCode::MOVE, extra, v.var_ridx, 0)
        else
          fs.code_abc(OpCode::GETUPVAL, extra, v.info, 0)
        end
        fs.reserve_regs(1)
      end

      # Stores the value on top of the stack into *var* ('storevartop').
      private def store_var_top(fs : FuncState, var : ExpDesc) : Nil
        fs.store_var(var, ExpDesc.new(ExpKind::VNONRELOC, fs.freereg - 1))
      end

      # Parses the rest of a multiple assignment ('restassign').
      private def rest_assign(lh : LhsAssign, nvars : Int32) : Nil
        @ls.syntax_error("syntax error") unless lh.v.k.variable?
        check_readonly(lh.v)
        if test_next(','.ord)
          nv = LhsAssign.new(lh)
          suffixed_exp(nv.v)
          check_conflict(lh, nv.v) unless nv.v.k.indexed?
          enter_level
          rest_assign(nv, nvars + 1)
          leave_level
        else
          e = ExpDesc.new
          check_next('='.ord)
          nexps = explist(e)
          if nexps != nvars
            adjust_assign(nvars, nexps, e)
          else
            fs.set_one_ret(e)
            fs.store_var(lh.v, e)
            return
          end
        end
        store_var_top(fs, lh.v)
      end

      # Parses a condition and returns its false exit list ('cond').
      private def cond : Int32
        v = ExpDesc.new
        expr(v)
        v.k = ExpKind::VFALSE if v.k.vnil?
        fs.go_if_true(v)
        v.f
      end

      # Parses a goto statement ('gotostat').
      private def goto_stat(line : Int32) : Nil
        new_goto_entry(str_checkname, line)
      end

      # Parses a break statement ('breakstat').
      private def break_stat(line : Int32) : Nil
        bl = fs.bl
        while bl && bl.isloop == 0
          bl = bl.previous
        end
        @ls.syntax_error("break outside loop") unless bl
        bl.isloop = 2
        @ls.next
        new_goto_entry(@ls.brkn, line)
      end

      # Raises an error when label *name* is already visible ('checkrepeated').
      private def check_repeated(name : Str) : Nil
        if lb = find_label(name, fs.firstlabel)
          @ls.sem_error("label '#{name}' already defined on line #{lb.line}")
        end
      end

      # Parses a label statement ('labelstat').
      private def label_stat(name : Str, line : Int32) : Nil
        check_next(Tk::DBCOLON)
        while tok == ';'.ord || tok == Tk::DBCOLON
          statement
        end
        check_repeated(name)
        create_label(name, line, block_follow(false))
      end

      # Parses a while statement ('whilestat').
      private def while_stat(line : Int32) : Nil
        fs = self.fs
        @ls.next
        whileinit = fs.get_label
        condexit = cond
        enter_block(fs, 1)
        check_next(Tk::DO)
        block
        fs.jump_to(whileinit)
        check_match(Tk::END, Tk::WHILE, line)
        leave_block(fs)
        fs.patch_to_here(condexit)
      end

      # Parses a repeat statement ('repeatstat').
      private def repeat_stat(line : Int32) : Nil
        fs = self.fs
        repeat_init = fs.get_label
        enter_block(fs, 1)
        bl2 = enter_block(fs, 0)
        @ls.next
        stat_list
        check_match(Tk::UNTIL, Tk::REPEAT, line)
        condexit = cond
        if bl2.upval?
          exit = fs.jump
          fs.patch_to_here(condexit)
          fs.code_abc(OpCode::CLOSE, fs.reg_level(bl2.nactvar), 0, 0)
          condexit = fs.jump
          fs.patch_to_here(exit)
        end
        fs.patch_list(condexit, repeat_init)
        leave_block(fs)
        leave_block(fs)
      end

      # Parses an expression into the next register ('exp1').
      private def exp1 : Nil
        e = ExpDesc.new
        expr(e)
        fs.exp2nextreg(e)
      end

      # Makes the loop jump at *pc* go to *dest* ('fixforjump').
      private def fix_for_jump(fs : FuncState, pc : Int32, dest : Int32, back : Bool) : Nil
        offset = dest - (pc + 1)
        offset = -offset if back
        @ls.syntax_error("control structure too long") if offset > Instr::MAXARG_BX
        fs.f.code[pc] = Instr.set_bx(fs.f.code[pc], offset)
      end

      # Parses the body of a for loop ('forbody').
      private def for_body(base : Int32, line : Int32, nvars : Int32, isgen : Bool) : Nil
        fs = self.fs
        check_next(Tk::DO)
        prep = fs.code_abx(isgen ? OpCode::TFORPREP : OpCode::FORPREP, base, 0)
        fs.freereg -= 1
        enter_block(fs, 0)
        adjust_local_vars(nvars)
        fs.reserve_regs(nvars)
        block
        leave_block(fs)
        fix_for_jump(fs, prep, fs.get_label, false)
        if isgen
          fs.code_abc(OpCode::TFORCALL, base, 0, nvars)
          fs.fix_line(line)
        end
        endfor = fs.code_abx(isgen ? OpCode::TFORLOOP : OpCode::FORLOOP, base, 0)
        fix_for_jump(fs, endfor, prep + 1, true)
        fs.fix_line(line)
      end

      # Parses a numeric for loop ('fornum').
      private def for_num(varname : Str, line : Int32) : Nil
        fs = self.fs
        base = fs.freereg
        new_localvar("(for state)")
        new_localvar("(for state)")
        new_varkind(varname, VarKind::CONST)
        check_next('='.ord)
        exp1
        check_next(','.ord)
        exp1
        if test_next(','.ord)
          exp1
        else
          fs.code_int(fs.freereg, 1_i64)
          fs.reserve_regs(1)
        end
        adjust_local_vars(2)
        for_body(base, line, 1, false)
      end

      # Parses a generic for loop ('forlist').
      private def for_list(indexname : Str) : Nil
        fs = self.fs
        e = ExpDesc.new
        nvars = 4
        base = fs.freereg
        new_localvar("(for state)")
        new_localvar("(for state)")
        new_localvar("(for state)")
        new_varkind(indexname, VarKind::CONST)
        while test_next(','.ord)
          new_localvar(str_checkname)
          nvars += 1
        end
        check_next(Tk::IN)
        line = @ls.linenumber
        adjust_assign(4, explist(e), e)
        adjust_local_vars(3)
        mark_to_be_closed(fs)
        fs.check_stack(2)
        for_body(base, line, nvars - 3, true)
      end

      # Parses a for statement ('forstat').
      private def for_stat(line : Int32) : Nil
        fs = self.fs
        enter_block(fs, 1)
        @ls.next
        varname = str_checkname
        case tok
        when '='.ord         then for_num(varname, line)
        when ','.ord, Tk::IN then for_list(varname)
        else                      @ls.syntax_error("'=' or 'in' expected")
        end
        check_match(Tk::END, Tk::FOR, line)
        leave_block(fs)
      end

      # Parses a condition and its then block; returns the updated escape list ('test_then_block').
      private def test_then_block(escapelist : Int32) : Int32
        fs = self.fs
        @ls.next
        condtrue = cond
        check_next(Tk::THEN)
        block
        if tok == Tk::ELSE || tok == Tk::ELSEIF
          escapelist = fs.concat(escapelist, fs.jump)
        end
        fs.patch_to_here(condtrue)
        escapelist
      end

      # Parses an if statement ('ifstat').
      private def if_stat(line : Int32) : Nil
        escapelist = test_then_block(NO_JUMP)
        while tok == Tk::ELSEIF
          escapelist = test_then_block(escapelist)
        end
        block if test_next(Tk::ELSE)
        check_match(Tk::END, Tk::IF, line)
        fs.patch_to_here(escapelist)
      end

      # Parses a local function statement ('localfunc').
      private def local_func : Nil
        fs = self.fs
        b = ExpDesc.new
        fvar = fs.nactvar
        new_localvar(str_checkname)
        adjust_local_vars(1)
        body(b, false, @ls.linenumber)
        local_debug_info(fs, fvar).as(LocVar).startpc = fs.pc
      end

      # Parses an optional variable attribute; returns its kind or *df* ('getvarattribute').
      private def get_var_attribute(df : UInt8) : UInt8
        if test_next('<'.ord)
          attr = str_checkname
          check_next('>'.ord)
          if attr == "const"
            return VarKind::CONST
          elsif attr == "close"
            return VarKind::TOCLOSE
          else
            @ls.sem_error("unknown attribute '#{attr}'")
          end
        end
        df
      end

      # Codes the TBC of the to-be-closed variable *level*, if any ('checktoclose').
      private def check_to_close(fs : FuncState, level : Int32) : Nil
        return if level == -1
        mark_to_be_closed(fs)
        fs.code_abc(OpCode::TBC, fs.reg_level(level), 0, 0)
      end

      # Parses a local statement ('localstat').
      private def local_stat : Nil
        fs = self.fs
        toclose = -1
        vidx = 0
        nvars = 0
        e = ExpDesc.new
        defkind = get_var_attribute(VarKind::REG)
        loop do
          vname = str_checkname
          kind = get_var_attribute(defkind)
          vidx = new_varkind(vname, kind)
          if kind == VarKind::TOCLOSE
            @ls.sem_error("multiple to-be-closed variables in local list") if toclose != -1
            toclose = fs.nactvar + nvars
          end
          nvars += 1
          break unless test_next(','.ord)
        end
        if test_next('='.ord)
          nexps = explist(e)
        else
          e.k = ExpKind::VVOID
          nexps = 0
        end
        var = fs.var_desc(vidx)
        isconst, value = nvars == nexps && var.kind == VarKind::CONST ? fs.exp2const(e) : {false, nil}
        if isconst
          var.k = value
          var.kind = VarKind::CTC
          adjust_local_vars(nvars - 1)
          fs.nactvar += 1
        else
          adjust_assign(nvars, nexps, e)
          adjust_local_vars(nvars)
        end
        check_to_close(fs, toclose)
      end

      # Parses an optional global attribute; returns its kind or *df* ('getglobalattribute').
      private def get_global_attribute(df : UInt8) : UInt8
        case kind = get_var_attribute(df)
        when VarKind::TOCLOSE
          @ls.sem_error("global variables cannot be to-be-closed")
        when VarKind::CONST
          VarKind::GCONST
        else
          kind
        end
      end

      # Codes the check that global *varname* is undefined ('checkglobal').
      private def check_global(varname : Str, line : Int32) : Nil
        var = ExpDesc.new
        build_global(varname, var)
        fs.code_check_global(var, var.ind_keystr, line)
      end

      # Parses and stores the initial values of declared globals ('initglobal').
      private def init_global(nvars : Int32, firstidx : Int32, n : Int32, line : Int32) : Nil
        if n == nvars
          e = ExpDesc.new
          nexps = explist(e)
          adjust_assign(nvars, nexps, e)
        else
          fs = self.fs
          var = ExpDesc.new
          varname = fs.var_desc(firstidx + n).name.as(Str)
          build_global(varname, var)
          enter_level
          init_global(nvars, firstidx, n + 1, line)
          leave_level
          check_global(varname, line)
          store_var_top(fs, var)
        end
      end

      # Parses the names of a global declaration ('globalnames').
      private def global_names(defkind : UInt8) : Nil
        fs = self.fs
        nvars = 0
        lastidx = 0
        loop do
          vname = str_checkname
          kind = get_global_attribute(defkind)
          lastidx = new_varkind(vname, kind)
          nvars += 1
          break unless test_next(','.ord)
        end
        init_global(nvars, lastidx - nvars + 1, 0, @ls.linenumber) if test_next('='.ord)
        fs.nactvar += nvars
      end

      # Parses a global declaration ('globalstat').
      private def global_stat : Nil
        fs = self.fs
        defkind = get_global_attribute(VarKind::GREG)
        if test_next('*'.ord)
          new_varkind(nil, defkind)
          fs.nactvar += 1
        else
          global_names(defkind)
        end
      end

      # Parses a global function statement ('globalfunc').
      private def global_func(line : Int32) : Nil
        fs = self.fs
        var = ExpDesc.new
        b = ExpDesc.new
        fname = str_checkname
        new_varkind(fname, VarKind::GREG)
        fs.nactvar += 1
        build_global(fname, var)
        body(b, false, @ls.linenumber)
        check_global(fname, line)
        fs.store_var(var, b)
        fs.fix_line(line)
      end

      # Parses a global statement ('globalstatfunc').
      private def global_stat_func(line : Int32) : Nil
        @ls.next
        if test_next(Tk::FUNCTION)
          global_func(line)
        else
          global_stat
        end
      end

      # Parses a function name into *v*; returns whether it is a method ('funcname').
      private def func_name(v : ExpDesc) : Bool
        single_var(v)
        while tok == '.'.ord
          field_sel(v)
        end
        return false unless tok == ':'.ord
        field_sel(v)
        true
      end

      # Parses a function statement ('funcstat').
      private def func_stat(line : Int32) : Nil
        v = ExpDesc.new
        b = ExpDesc.new
        @ls.next
        ismethod = func_name(v)
        check_readonly(v)
        body(b, ismethod, line)
        fs.store_var(v, b)
        fs.fix_line(line)
      end

      # Parses an assignment or a call statement ('exprstat').
      private def expr_stat : Nil
        fs = self.fs
        lh = LhsAssign.new(nil)
        v = lh.v
        suffixed_exp(v)
        if tok == '='.ord || tok == ','.ord
          rest_assign(lh, 1)
        else
          @ls.syntax_error("syntax error") unless v.k.vcall?
          code = fs.f.code
          code[v.info] = Instr.set_c(code[v.info], 1)
        end
      end

      # Parses a return statement ('retstat').
      private def ret_stat : Nil
        fs = self.fs
        e = ExpDesc.new
        first = fs.nvarstack
        if block_follow(true) || tok == ';'.ord
          nret = 0
        else
          nret = explist(e)
          if e.k.multret?
            fs.set_multret(e)
            if e.k.vcall? && nret == 1 && !fs.block.insidetbc?
              code = fs.f.code
              code[e.info] = Instr.set_op(code[e.info], OpCode::TAILCALL)
            end
            nret = MULTRET
          elsif nret == 1
            first = fs.exp2anyreg(e)
          else
            fs.exp2nextreg(e)
          end
        end
        fs.ret(first, nret)
        test_next(';'.ord)
      end

      # Returns whether the current name starts a 'global' statement (LUA_COMPAT_GLOBAL).
      private def global_statement? : Bool
        return false unless tok == Tk::NAME && @ls.t.sem == @ls.glbn
        lk = @ls.lookahead
        lk == '<'.ord || lk == Tk::NAME || lk == '*'.ord || lk == Tk::FUNCTION
      end

      # Parses a statement ('statement').
      private def statement : Nil
        line = @ls.linenumber
        enter_level
        case tok
        when ';'.ord
          @ls.next
        when Tk::IF
          if_stat(line)
        when Tk::WHILE
          while_stat(line)
        when Tk::DO
          @ls.next
          block
          check_match(Tk::END, Tk::DO, line)
        when Tk::FOR
          for_stat(line)
        when Tk::REPEAT
          repeat_stat(line)
        when Tk::FUNCTION
          func_stat(line)
        when Tk::LOCAL
          @ls.next
          if test_next(Tk::FUNCTION)
            local_func
          else
            local_stat
          end
        when Tk::DBCOLON
          @ls.next
          label_stat(str_checkname, line)
        when Tk::RETURN
          @ls.next
          ret_stat
        when Tk::BREAK
          break_stat(line)
        when Tk::GOTO
          @ls.next
          goto_stat(line)
        else
          if global_statement?
            global_stat_func(line)
          else
            expr_stat
          end
        end
        fs = self.fs
        fs.freereg = fs.nvarstack
        leave_level
      end

      # Compiles the whole chunk as a vararg function with an `_ENV` upvalue ('mainfunc').
      protected def main_func : Proto
        f = Proto.new
        fs = open_func(f)
        set_vararg(fs)
        alloc_upvalue(fs, UpvalDesc.new(@ls.envn, true, 0_u8, VarKind::REG))
        @ls.next
        stat_list
        check(Tk::EOS)
        close_func
        f
      end
    end
  end
end
