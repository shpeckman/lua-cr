module Lua
  private module Compiler
    # Marks the end of a jump list ('NO_JUMP').
    NO_JUMP = -1
    # Number of results meaning "all of them" ('LUA_MULTRET').
    MULTRET = -1
    # Maximum index of a constant usable as an RK operand ('MAXINDEXRK').
    MAXINDEXRK = Instr::MAXARG_B
    # Maximum number of registers of a function ('MAX_FSTACK').
    MAX_FSTACK = Instr::MAXARG_A
    # Maximum number of active local variables per function ('MAXVARS').
    MAXVARS = 200
    # Maximum number of upvalues of a function ('MAXUPVAL').
    MAXUPVAL = 255
    # Maximum nesting depth of syntactical constructs ('LUAI_MAXCCALLS').
    MAXCCALLS = 200

    # Metamethod events of arithmetic and bitwise operators (ltm.h 'TMS').
    TM_ADD =  6
    TM_SUB =  7
    TM_SHL = 16
    TM_SHR = 17

    # Kinds of expression descriptors ('expkind').
    enum ExpKind : UInt8
      VVOID
      VNIL
      VTRUE
      VFALSE
      VK
      VKFLT
      VKINT
      VKSTR
      VNONRELOC
      VLOCAL
      VVARGVAR
      VGLOBAL
      VUPVAL
      VCONST
      VINDEXED
      VVARGIND
      VINDEXUP
      VINDEXI
      VINDEXSTR
      VJMP
      VRELOC
      VCALL
      VVARARG

      # Returns whether the kind denotes an assignable variable ('vkisvar').
      def variable? : Bool
        VLOCAL <= self <= VINDEXSTR
      end

      # Returns whether the kind denotes an indexed variable ('vkisindexed').
      def indexed? : Bool
        VINDEXED <= self <= VINDEXSTR
      end

      # Returns whether the kind can produce multiple results ('hasmultret').
      def multret? : Bool
        self == VCALL || self == VVARARG
      end
    end

    # Binary operators ('BinOpr').
    enum BinOpr : UInt8
      ADD
      SUB
      MUL
      MOD
      POW
      DIV
      IDIV
      BAND
      BOR
      BXOR
      SHL
      SHR
      CONCAT
      EQ
      LT
      LE
      NE
      GT
      GE
      AND
      OR
      NOBINOPR
    end

    # Unary operators ('UnOpr').
    enum UnOpr : UInt8
      MINUS
      BNOT
      NOT
      LEN
      NOUNOPR
    end

    # Description of a (possibly delayed) expression ('expdesc').
    class ExpDesc
      property k : ExpKind = ExpKind::VVOID
      # Generic payload: register, pc, constant or upvalue index.
      property info : Int32 = 0
      property ival : Int64 = 0_i64
      property nval : Float64 = 0.0
      setter strval : Str? = nil
      # Table register or upvalue of an indexed variable.
      property ind_t : Int32 = 0
      # Key register or constant index of an indexed variable.
      property ind_idx : Int32 = 0
      property? ind_ro : Bool = false
      # Constant index of a string key, or -1.
      property ind_keystr : Int32 = -1
      property var_ridx : Int32 = 0
      property var_vidx : Int32 = 0
      # Patch list of "exit when true".
      property t : Int32 = NO_JUMP
      # Patch list of "exit when false".
      property f : Int32 = NO_JUMP

      def initialize
      end

      def initialize(k : ExpKind, info : Int32)
        init(k, info)
      end

      def strval : Str
        @strval.as(Str)
      end

      # Resets the descriptor to kind *k* with payload *info* ('init_exp').
      def init(k : ExpKind, info : Int32) : self
        @f = @t = NO_JUMP
        @k = k
        @info = info
        self
      end

      # Turns the descriptor into a string constant ('codestring').
      def init_string(s : Str) : self
        @f = @t = NO_JUMP
        @k = ExpKind::VKSTR
        @strval = s
        self
      end

      def has_jumps? : Bool
        @t != @f
      end

      # Copies every field of *o* into the receiver.
      def copy_from(o : ExpDesc) : Nil
        @k = o.@k
        @info = o.@info
        @ival = o.@ival
        @nval = o.@nval
        @strval = o.@strval
        @ind_t = o.@ind_t
        @ind_idx = o.@ind_idx
        @ind_ro = o.@ind_ro
        @ind_keystr = o.@ind_keystr
        @var_ridx = o.@var_ridx
        @var_vidx = o.@var_vidx
        @t = o.@t
        @f = o.@f
      end

      # Exchanges the contents of the receiver and *o* ('swapexps').
      def swap(o : ExpDesc) : Nil
        tmp = dup
        copy_from(o)
        o.copy_from(tmp)
      end
    end

    # Description of an active variable declaration ('Vardesc').
    class Vardesc
      property kind : UInt8
      property ridx : Int32 = 0
      # Index of the variable in the prototype's `locvars`.
      property pidx : Int32 = 0
      getter name : Str?
      # Value of a compile-time constant.
      property k : Value = nil

      def initialize(@name : Str?, @kind : UInt8)
      end

      # Returns whether the variable lives in a register ('varinreg').
      def in_reg? : Bool
        @kind <= VarKind::TOCLOSE
      end

      # Returns whether the variable is a global declaration ('varglobal').
      def global? : Bool
        @kind >= VarKind::GREG
      end
    end

    # Description of a pending goto or of a label ('Labeldesc').
    class Labeldesc
      property name : Str
      property pc : Int32
      property line : Int32
      property nactvar : Int32
      property? close : Bool = false

      def initialize(@name : Str, @line : Int32, @nactvar : Int32, @pc : Int32)
      end
    end

    # Stack of active variable descriptors ('Dyndata.actvar').
    #
    # Removed entries stay readable until overwritten, as resolving pending
    # gotos at the end of a block inspects the variables it just closed.
    class VarList
      @list = [] of Vardesc
      getter size = 0

      def [](i : Int32) : Vardesc
        @list[i]
      end

      def <<(var : Vardesc) : self
        if @size < @list.size
          @list[@size] = var
        else
          @list << var
        end
        @size += 1
        self
      end

      # Removes the last *n* entries.
      def pop(n : Int32) : Nil
        @size -= n
      end
    end

    # Parser data shared by all functions of a chunk ('Dyndata').
    class Dyndata
      getter actvar = VarList.new
      getter gt = [] of Labeldesc
      getter label = [] of Labeldesc
    end

    # Nested block of the function being compiled ('BlockCnt').
    class BlockCnt
      property previous : BlockCnt?
      property firstlabel : Int32
      property firstgoto : Int32
      property nactvar : Int32
      # Whether some variable in the block is an upvalue.
      property? upval : Bool = false
      # 0: not a loop; 1: loop; 2: loop with a pending break.
      property isloop : UInt8
      property? insidetbc : Bool

      def initialize(@previous : BlockCnt?, @firstlabel : Int32, @firstgoto : Int32, @nactvar : Int32, @isloop : UInt8, @insidetbc : Bool)
      end
    end

    # Raises when an array of *size* elements cannot grow past *limit* ('luaM_growvector').
    def self.check_grow(size : Int32, limit : Int32, what : String) : Nil
      raise SyntaxError.new("too many #{what} (limit is #{limit})") if size >= limit
    end

    # State of a function being compiled, with the code generator (lcode.c).
    class FuncState
      private LIMLINEDIFF = 0x80

      getter f : Proto
      getter prev : FuncState?
      getter ls : Lexer
      property bl : BlockCnt? = nil
      # Last pc that is a jump target.
      property lasttarget : Int32 = 0
      property previousline : Int32
      property firstlocal : Int32
      property firstlabel : Int32
      property nactvar : Int32 = 0
      property freereg : Int32 = 0
      property iwthabs : Int32 = 0
      property? needclose : Bool = false

      # Constant cache ('kcache'), split by key type.
      @kint = {} of Int64 => Int32
      @kflt = {} of Float64 => Int32
      @kstr = {} of Str => Int32
      @ktrue = -1
      @kfalse = -1
      @knil = -1
      @kzero = -1

      # Mirrors the field setup of 'open_func'.
      def initialize(@f : Proto, @prev : FuncState?, @ls : Lexer)
        @previousline = @f.linedefined
        @firstlocal = @ls.dyd.actvar.size
        @firstlabel = @ls.dyd.label.size
        @f.source = @ls.source
        @f.maxstacksize = 2_u8
      end

      def pc : Int32
        @f.code.size
      end

      def block : BlockCnt
        @bl.as(BlockCnt)
      end

      # Returns the active variable *vidx* of this function ('getlocalvardesc').
      def var_desc(vidx : Int32) : Vardesc
        @ls.dyd.actvar[@firstlocal + vidx]
      end

      # Returns the number of registers used by the first *nvar* variables ('reglevel').
      def reg_level(nvar : Int32) : Int32
        while nvar > 0
          nvar -= 1
          vd = var_desc(nvar)
          return vd.ridx + 1 if vd.in_reg?
        end
        0
      end

      # Returns the number of registers used by active variables ('luaY_nvarstack').
      def nvarstack : Int32
        reg_level(@nactvar)
      end

      # Raises the error for exceeding *limit* items of kind *what* ('errorlimit').
      def error_limit(limit : Int32, what : String) : NoReturn
        line = @f.linedefined
        where = line == 0 ? "main function" : "function at line #{line}"
        @ls.syntax_error("too many #{what} (limit is #{limit}) in #{where}")
      end

      # Raises the error for exceeding the limit *l* when *v* is above it ('luaY_checklimit').
      def check_limit(v : Int32, l : Int32, what : String) : Nil
        error_limit(l, what) if v > l
      end

      # Returns whether *e* is a numeral without jumps ('tonumeral').
      private def numeral?(e : ExpDesc) : Bool
        !e.has_jumps? && (e.k.vkint? || e.k.vkflt?)
      end

      private def numeral_value(e : ExpDesc) : Value
        e.k.vkint? ? e.ival : e.nval
      end

      # Returns whether *e* has a constant value, and that value ('luaK_exp2const').
      def exp2const(e : ExpDesc) : {Bool, Value}
        return {false, nil} if e.has_jumps?
        case e.k
        when .vfalse? then {true, false}
        when .vtrue?  then {true, true}
        when .vnil?   then {true, nil}
        when .vkstr?  then {true, e.strval}
        when .vconst? then {true, @ls.dyd.actvar[e.info].k}
        when .vkint?  then {true, e.ival}
        when .vkflt?  then {true, e.nval}
        else               {false, nil}
        end
      end

      # Returns the pc of the previous instruction, or -1 when the current pc
      # may be a jump target ('previousinstruction').
      private def previous_pc : Int32
        pc > @lasttarget ? pc - 1 : -1
      end

      # Loads nil into *n* registers from *from*, merging with a previous LOADNIL ('luaK_nil').
      def code_nil(from : Int32, n : Int32) : Nil
        l = from + n - 1
        prev = previous_pc
        if prev >= 0 && Instr.op(i = @f.code[prev]) == OpCode::LOADNIL
          pfrom = Instr.a(i)
          pl = pfrom + Instr.b(i)
          if (pfrom <= from && from <= pl + 1) || (from <= pfrom && pfrom <= l + 1)
            from = pfrom if pfrom < from
            l = pl if pl > l
            @f.code[prev] = Instr.set_b(Instr.set_a(i, from), l - from)
            return
          end
        end
        code_abc(OpCode::LOADNIL, from, n - 1, 0)
      end

      # Returns the destination of the jump at *pc*, or `NO_JUMP` at the end of a list ('getjump').
      private def get_jump(pc : Int32) : Int32
        offset = Instr.sj(@f.code[pc])
        offset == NO_JUMP ? NO_JUMP : pc + 1 + offset
      end

      # Makes the jump at *pc* go to *dest* ('fixjump').
      private def fix_jump(pc : Int32, dest : Int32) : Nil
        offset = dest - (pc + 1)
        unless -Instr::OFFSET_SJ <= offset <= Instr::MAXARG_SJ - Instr::OFFSET_SJ
          @ls.syntax_error("control structure too long")
        end
        @f.code[pc] = Instr.set_sj(@f.code[pc], offset)
      end

      # Appends jump list *l2* to *l1* and returns the joined list ('luaK_concat').
      def concat(l1 : Int32, l2 : Int32) : Int32
        return l1 if l2 == NO_JUMP
        return l2 if l1 == NO_JUMP
        list = l1
        while (nxt = get_jump(list)) != NO_JUMP
          list = nxt
        end
        fix_jump(list, l2)
        l1
      end

      # Codes an unpatched jump and returns its pc ('luaK_jump').
      def jump : Int32
        code_sj(OpCode::JMP, NO_JUMP, 0)
      end

      # Codes a jump to *target* ('luaK_jumpto').
      def jump_to(target : Int32) : Nil
        patch_list(jump, target)
      end

      # Codes a return instruction ('luaK_ret').
      def ret(first : Int32, nret : Int32) : Nil
        op = case nret
             when 0 then OpCode::RETURN0
             when 1 then OpCode::RETURN1
             else        OpCode::RETURN
             end
        check_limit(nret + 1, Instr::MAXARG_B, "returns")
        code_abc(op, first, nret + 1, 0)
      end

      # Codes a test instruction followed by a jump and returns the jump pc ('condjump').
      private def cond_jump(op : OpCode, a : Int32, b : Int32, c : Int32, k : Int32) : Int32
        code_abck(op, a, b, c, k)
        jump
      end

      # Marks the current pc as a jump target and returns it ('luaK_getlabel').
      def get_label : Int32
        @lasttarget = pc
        pc
      end

      # Returns the pc of the instruction controlling the jump at *pc* ('getjumpcontrol').
      private def jump_control(pc : Int32) : Int32
        pc >= 1 && Instr.test?(Instr.op(@f.code[pc - 1])) ? pc - 1 : pc
      end

      # Fixes the destination register of the TESTSET controlling *node*; returns whether the jump produces a value ('patchtestreg').
      private def patch_test_reg(node : Int32, reg : Int32) : Bool
        ci = jump_control(node)
        i = @f.code[ci]
        return false unless Instr.op(i) == OpCode::TESTSET
        if reg != Instr::NO_REG && reg != Instr.b(i)
          @f.code[ci] = Instr.set_a(i, reg)
        else
          @f.code[ci] = Instr.abck(OpCode::TEST, Instr.b(i), 0, 0, Instr.k(i))
        end
        true
      end

      # Turns every TESTSET of *list* into a TEST ('removevalues').
      private def remove_values(list : Int32) : Nil
        while list != NO_JUMP
          patch_test_reg(list, Instr::NO_REG)
          list = get_jump(list)
        end
      end

      # Patches the jumps of *list*: value-producing ones to *vtarget* with register *reg*, the others to *dtarget* ('patchlistaux').
      private def patch_list_aux(list : Int32, vtarget : Int32, reg : Int32, dtarget : Int32) : Nil
        while list != NO_JUMP
          nxt = get_jump(list)
          if patch_test_reg(list, reg)
            fix_jump(list, vtarget)
          else
            fix_jump(list, dtarget)
          end
          list = nxt
        end
      end

      # Patches every jump in *list* to *target* ('luaK_patchlist').
      def patch_list(list : Int32, target : Int32) : Nil
        patch_list_aux(list, target, Instr::NO_REG, target)
      end

      # Patches every jump in *list* to the current pc ('luaK_patchtohere').
      def patch_to_here(list : Int32) : Nil
        patch_list(list, get_label)
      end

      # Records the line information of the instruction just coded ('savelineinfo').
      private def save_line_info(line : Int32) : Nil
        linedif = line - @previousline
        pc = self.pc - 1
        old = @iwthabs
        if linedif.abs >= LIMLINEDIFF || ((@iwthabs = old + 1) && old >= Proto::MAXIWTHABS)
          @f.abslineinfo << AbsLineInfo.new(pc, line)
          linedif = Proto::ABSLINEINFO.to_i32
          @iwthabs = 1
        end
        @f.lineinfo << linedif.to_i8!
        @previousline = line
      end

      # Removes the line information of the last instruction ('removelastlineinfo').
      private def remove_last_line_info : Nil
        last = @f.lineinfo.pop
        if last != Proto::ABSLINEINFO
          @previousline -= last
          @iwthabs -= 1
        else
          @f.abslineinfo.pop
          @iwthabs = Proto::MAXIWTHABS + 1
        end
      end

      # Removes the last instruction ('removelastinstruction').
      private def remove_last_instruction : Nil
        remove_last_line_info
        @f.code.pop
      end

      # Appends instruction *i* and returns its pc ('luaK_code').
      def code(i : UInt32) : Int32
        @f.code << i
        save_line_info(@ls.lastline)
        pc - 1
      end

      # Codes an iABC instruction and returns its pc ('luaK_codeABCk').
      def code_abck(o : OpCode, a : Int32, b : Int32, c : Int32, k : Int32) : Int32
        code(Instr.abck(o, a, b, c, k))
      end

      # Codes an iABC instruction with k = 0 and returns its pc ('luaK_codeABC').
      def code_abc(o : OpCode, a : Int32, b : Int32, c : Int32) : Int32
        code(Instr.abck(o, a, b, c, 0))
      end

      # Codes an ivABC instruction and returns its pc ('luaK_codevABCk').
      def code_vabck(o : OpCode, a : Int32, b : Int32, c : Int32, k : Int32) : Int32
        code(Instr.vabck(o, a, b, c, k))
      end

      # Codes an iABx instruction and returns its pc ('luaK_codeABx').
      def code_abx(o : OpCode, a : Int32, bx : Int32) : Int32
        code(Instr.abx(o, a, bx))
      end

      # Codes an iAsBx instruction and returns its pc ('codeAsBx').
      private def code_asbx(o : OpCode, a : Int32, sbx : Int32) : Int32
        code(Instr.asbx(o, a, sbx))
      end

      # Codes an isJ instruction and returns its pc ('codesJ').
      private def code_sj(o : OpCode, sj : Int32, k : Int32) : Int32
        code(Instr.sj(o, sj, k))
      end

      # Codes an EXTRAARG instruction and returns its pc ('codeextraarg').
      private def code_extra_arg(a : Int32) : Int32
        code(Instr.iax(OpCode::EXTRAARG, a))
      end

      # Codes a load of constant *k* into *reg* and returns its pc ('luaK_codek').
      private def code_k(reg : Int32, k : Int32) : Int32
        if k <= Instr::MAXARG_BX
          code_abx(OpCode::LOADK, reg, k)
        else
          p = code_abx(OpCode::LOADKX, reg, 0)
          code_extra_arg(k)
          p
        end
      end

      # Grows the frame size to fit *n* more registers ('luaK_checkstack').
      def check_stack(n : Int32) : Nil
        newstack = @freereg + n
        if newstack > @f.maxstacksize
          check_limit(newstack, MAX_FSTACK, "registers")
          @f.maxstacksize = newstack.to_u8
        end
      end

      # Reserves *n* registers ('luaK_reserveregs').
      def reserve_regs(n : Int32) : Nil
        check_stack(n)
        @freereg += n
      end

      # Frees register *reg* when it is not a local variable ('freereg').
      private def free_reg(reg : Int32) : Nil
        @freereg -= 1 if reg >= nvarstack
      end

      # Frees two registers in the proper order ('freeregs').
      private def free_regs(r1 : Int32, r2 : Int32) : Nil
        if r1 > r2
          free_reg(r1)
          free_reg(r2)
        else
          free_reg(r2)
          free_reg(r1)
        end
      end

      # Frees the register used by *e*, if any ('freeexp').
      def free_exp(e : ExpDesc) : Nil
        free_reg(e.info) if e.k.vnonreloc?
      end

      # Frees the registers used by *e1* and *e2* in the proper order ('freeexps').
      private def free_exps(e1 : ExpDesc, e2 : ExpDesc) : Nil
        r1 = e1.k.vnonreloc? ? e1.info : -1
        r2 = e2.k.vnonreloc? ? e2.info : -1
        free_regs(r1, r2)
      end

      # Appends constant *v* and returns its index ('addk').
      private def add_k(v : Value) : Int32
        k = @f.k.size
        Compiler.check_grow(k, Instr::MAXARG_AX, "constants")
        @f.k << v
        k
      end

      # Returns the constant index of string *s* ('stringK').
      private def string_k(s : Str) : Int32
        @kstr[s]? || (@kstr[s] = add_k(s))
      end

      # Returns the constant index of integer *n* ('luaK_intK').
      private def int_k(n : Int64) : Int32
        @kint[n]? || (@kint[n] = add_k(n))
      end

      # Returns the constant index of float *r* ('luaK_numberK').
      # Float keys are perturbed so that they never collide with integer keys;
      # zero uses a key of its own.
      private def number_k(r : Float64) : Int32
        if r == 0
          @kzero = add_k(r) if @kzero < 0
          return @kzero
        end
        k = r * (1.0 + Float64::EPSILON)
        unless Numbers.float_to_int?(k)
          n = @kflt[k]? || (@kflt[k] = add_k(r))
          return n if Values.raw_equal?(@f.k[n], r)
        end
        add_k(r)
      end

      # Returns the constant index of `false` ('boolF').
      private def bool_f : Int32
        @kfalse = add_k(false) if @kfalse < 0
        @kfalse
      end

      # Returns the constant index of `true` ('boolT').
      private def bool_t : Int32
        @ktrue = add_k(true) if @ktrue < 0
        @ktrue
      end

      # Returns the constant index of `nil` ('nilK').
      private def nil_k : Int32
        @knil = add_k(nil) if @knil < 0
        @knil
      end

      # Returns whether *i* fits in the signed C argument ('fitsC').
      def self.fits_c?(i : Int64) : Bool
        -Instr::OFFSET_SC <= i <= Instr::MAXARG_C - Instr::OFFSET_SC
      end

      # Returns whether *i* fits in the signed Bx argument ('fitsBx').
      def self.fits_bx?(i : Int64) : Bool
        -Instr::OFFSET_SBX <= i <= Instr::MAXARG_BX - Instr::OFFSET_SBX
      end

      # Loads integer *i* into register *reg* ('luaK_int').
      def code_int(reg : Int32, i : Int64) : Nil
        if FuncState.fits_bx?(i)
          code_asbx(OpCode::LOADI, reg, i.to_i32)
        else
          code_k(reg, int_k(i))
        end
      end

      # Codes a load of float *f* into *reg* ('luaK_float').
      private def code_float(reg : Int32, f : Float64) : Nil
        fi = Numbers.float_to_int?(f)
        if fi && FuncState.fits_bx?(fi)
          code_asbx(OpCode::LOADF, reg, fi.to_i32)
        else
          code_k(reg, number_k(f))
        end
      end

      # Codes the check that the global *var* is not yet defined ('luaK_codecheckglobal').
      def code_check_global(var : ExpDesc, k : Int32, line : Int32) : Nil
        exp2anyreg(var)
        fix_line(line)
        k = k >= Instr::MAXARG_BX ? 0 : k + 1
        code_abx(OpCode::ERRNNIL, var.info, k)
        fix_line(line)
        free_exp(var)
      end

      # Turns *e* into the constant expression of value *v* ('const2exp').
      private def const2exp(v : Value, e : ExpDesc) : Nil
        case v
        when Int64
          e.k = ExpKind::VKINT
          e.ival = v
        when Float64
          e.k = ExpKind::VKFLT
          e.nval = v
        when false
          e.k = ExpKind::VFALSE
        when true
          e.k = ExpKind::VTRUE
        when Nil
          e.k = ExpKind::VNIL
        when Str
          e.k = ExpKind::VKSTR
          e.strval = v
        end
      end

      # Fixes the number of results of a multi-result expression ('luaK_setreturns').
      def set_returns(e : ExpDesc, nresults : Int32) : Nil
        check_limit(nresults + 1, Instr::MAXARG_C, "multiple results")
        i = Instr.set_c(@f.code[e.info], nresults + 1)
        if e.k.vcall?
          @f.code[e.info] = i
        else
          @f.code[e.info] = Instr.set_a(i, @freereg)
          reserve_regs(1)
        end
      end

      # Makes the open call or vararg *e* return all its results ('luaK_setmultret').
      def set_multret(e : ExpDesc) : Nil
        set_returns(e, MULTRET)
      end

      # Turns string expression *e* into a constant and returns its index ('str2K').
      private def str2k(e : ExpDesc) : Int32
        e.info = string_k(e.strval)
        e.k = ExpKind::VK
        e.info
      end

      # Adjusts a multi-result expression to one result ('luaK_setoneret').
      def set_one_ret(e : ExpDesc) : Nil
        if e.k.vcall?
          e.k = ExpKind::VNONRELOC
          e.info = Instr.a(@f.code[e.info])
        elsif e.k.vvararg?
          @f.code[e.info] = Instr.set_c(@f.code[e.info], 2)
          e.k = ExpKind::VRELOC
        end
      end

      # Turns a vararg parameter into a regular local, which needs a vararg table ('luaK_vapar2local').
      def vapar2local(var : ExpDesc) : Nil
        @f.flag |= ProtoFlag::VATAB
        var.k = ExpKind::VLOCAL
      end

      # Ensures *e* is not a variable ('luaK_dischargevars').
      def discharge_vars(e : ExpDesc) : Nil
        case e.k
        when .vconst?
          const2exp(@ls.dyd.actvar[e.info].k, e)
        when .vvargvar?, .vlocal?
          vapar2local(e) if e.k.vvargvar?
          e.info = e.var_ridx
          e.k = ExpKind::VNONRELOC
        when .vupval?
          e.info = code_abc(OpCode::GETUPVAL, 0, e.info, 0)
          e.k = ExpKind::VRELOC
        when .vindexup?
          e.info = code_abc(OpCode::GETTABUP, 0, e.ind_t, e.ind_idx)
          e.k = ExpKind::VRELOC
        when .vindexi?
          free_reg(e.ind_t)
          e.info = code_abc(OpCode::GETI, 0, e.ind_t, e.ind_idx)
          e.k = ExpKind::VRELOC
        when .vindexstr?
          free_reg(e.ind_t)
          e.info = code_abc(OpCode::GETFIELD, 0, e.ind_t, e.ind_idx)
          e.k = ExpKind::VRELOC
        when .vindexed?
          free_regs(e.ind_t, e.ind_idx)
          e.info = code_abc(OpCode::GETTABLE, 0, e.ind_t, e.ind_idx)
          e.k = ExpKind::VRELOC
        when .vvargind?
          free_regs(e.ind_t, e.ind_idx)
          e.info = code_abc(OpCode::GETVARG, 0, e.ind_t, e.ind_idx)
          e.k = ExpKind::VRELOC
        when .vvararg?, .vcall?
          set_one_ret(e)
        end
      end

      # Puts the value of *e* into register *reg* ('discharge2reg').
      private def discharge2reg(e : ExpDesc, reg : Int32) : Nil
        discharge_vars(e)
        case e.k
        when .vnil?
          code_nil(reg, 1)
        when .vfalse?
          code_abc(OpCode::LOADFALSE, reg, 0, 0)
        when .vtrue?
          code_abc(OpCode::LOADTRUE, reg, 0, 0)
        when .vkstr?
          str2k(e)
          code_k(reg, e.info)
        when .vk?
          code_k(reg, e.info)
        when .vkflt?
          code_float(reg, e.nval)
        when .vkint?
          code_int(reg, e.ival)
        when .vreloc?
          @f.code[e.info] = Instr.set_a(@f.code[e.info], reg)
        when .vnonreloc?
          code_abc(OpCode::MOVE, reg, e.info, 0) if reg != e.info
        else
          return
        end
        e.info = reg
        e.k = ExpKind::VNONRELOC
      end

      # Puts the value of *e* into some register ('discharge2anyreg').
      private def discharge2anyreg(e : ExpDesc) : Nil
        unless e.k.vnonreloc?
          reserve_regs(1)
          discharge2reg(e, @freereg - 1)
        end
      end

      # Codes a boolean load into *a* and returns its pc as a jump target ('code_loadbool').
      private def code_loadbool(a : Int32, op : OpCode) : Int32
        get_label
        code_abc(op, a, 0, 0)
      end

      # Returns whether some jump of *list* does not produce a value ('need_value').
      private def need_value?(list : Int32) : Bool
        while list != NO_JUMP
          return true unless Instr.op(@f.code[jump_control(list)]) == OpCode::TESTSET
          list = get_jump(list)
        end
        false
      end

      # Puts the value of *e*, jumps included, into register *reg* ('exp2reg').
      private def exp2reg(e : ExpDesc, reg : Int32) : Nil
        discharge2reg(e, reg)
        e.t = concat(e.t, e.info) if e.k.vjmp?
        if e.has_jumps?
          p_f = p_t = NO_JUMP
          if need_value?(e.t) || need_value?(e.f)
            fj = e.k.vjmp? ? NO_JUMP : jump
            p_f = code_loadbool(reg, OpCode::LFALSESKIP)
            p_t = code_loadbool(reg, OpCode::LOADTRUE)
            patch_to_here(fj)
          end
          final = get_label
          patch_list_aux(e.f, final, reg, p_f)
          patch_list_aux(e.t, final, reg, p_t)
        end
        e.f = e.t = NO_JUMP
        e.info = reg
        e.k = ExpKind::VNONRELOC
      end

      # Puts *e* in the next free register ('luaK_exp2nextreg').
      def exp2nextreg(e : ExpDesc) : Nil
        discharge_vars(e)
        free_exp(e)
        reserve_regs(1)
        exp2reg(e, @freereg - 1)
      end

      # Puts *e* in some register and returns it ('luaK_exp2anyreg').
      def exp2anyreg(e : ExpDesc) : Int32
        discharge_vars(e)
        if e.k.vnonreloc?
          return e.info unless e.has_jumps?
          if e.info >= nvarstack
            exp2reg(e, e.info)
            return e.info
          end
        end
        exp2nextreg(e)
        e.info
      end

      # Puts the value of *e* into a register or an upvalue ('luaK_exp2anyregup').
      def exp2anyregup(e : ExpDesc) : Nil
        if !(e.k.vupval? || e.k.vvargvar?) || e.has_jumps?
          exp2anyreg(e)
        end
      end

      # Puts the value of *e* into a register or a constant ('luaK_exp2val').
      def exp2val(e : ExpDesc) : Nil
        if e.k.vjmp? || e.has_jumps?
          exp2anyreg(e)
        else
          discharge_vars(e)
        end
      end

      # Turns *e* into a constant operand when possible; returns whether it did ('luaK_exp2K').
      private def exp2k(e : ExpDesc) : Bool
        return false if e.has_jumps?
        info = case e.k
               when .vtrue?  then bool_t
               when .vfalse? then bool_f
               when .vnil?   then nil_k
               when .vkint?  then int_k(e.ival)
               when .vkflt?  then number_k(e.nval)
               when .vkstr?  then string_k(e.strval)
               when .vk?     then e.info
               else               return false
               end
        return false unless info <= MAXINDEXRK
        e.k = ExpKind::VK
        e.info = info
        true
      end

      # Turns *e* into a constant or register operand; returns whether it is a constant ('exp2RK').
      private def exp2rk(e : ExpDesc) : Bool
        return true if exp2k(e)
        exp2anyreg(e)
        false
      end

      # Codes an instruction whose C operand is a register or a constant ('codeABRK').
      private def code_abrk(o : OpCode, a : Int32, b : Int32, ec : ExpDesc) : Nil
        k = exp2rk(ec) ? 1 : 0
        code_abck(o, a, b, ec.info, k)
      end

      # Stores *ex* into variable *var* ('luaK_storevar').
      def store_var(var : ExpDesc, ex : ExpDesc) : Nil
        case var.k
        when .vlocal?
          free_exp(ex)
          exp2reg(ex, var.var_ridx)
          return
        when .vupval?
          e = exp2anyreg(ex)
          code_abc(OpCode::SETUPVAL, e, var.info, 0)
        when .vindexup?
          code_abrk(OpCode::SETTABUP, var.ind_t, var.ind_idx, ex)
        when .vindexi?
          code_abrk(OpCode::SETI, var.ind_t, var.ind_idx, ex)
        when .vindexstr?
          code_abrk(OpCode::SETFIELD, var.ind_t, var.ind_idx, ex)
        when .vvargind?, .vindexed?
          @f.flag |= ProtoFlag::VATAB if var.k.vvargind?
          code_abrk(OpCode::SETTABLE, var.ind_t, var.ind_idx, ex)
        end
        free_exp(ex)
      end

      # Negates the condition of the jump of *e* ('negatecondition').
      private def negate_condition(e : ExpDesc) : Nil
        ci = jump_control(e.info)
        i = @f.code[ci]
        @f.code[ci] = Instr.set_k(i, Instr.k(i) ^ 1)
      end

      # Codes a jump taken when *e* has truthiness *cond* and returns its pc ('jumponcond').
      private def jump_on_cond(e : ExpDesc, cond : Int32) : Int32
        if e.k.vreloc?
          ie = @f.code[e.info]
          if Instr.op(ie) == OpCode::NOT
            remove_last_instruction
            return cond_jump(OpCode::TEST, Instr.b(ie), 0, 0, cond ^ 1)
          end
        end
        discharge2anyreg(e)
        free_exp(e)
        cond_jump(OpCode::TESTSET, Instr::NO_REG, e.info, 0, cond)
      end

      # Emits code to go through if *e* is true, jump otherwise ('luaK_goiftrue').
      def go_if_true(e : ExpDesc) : Nil
        discharge_vars(e)
        pc = case e.k
             when .vjmp?
               negate_condition(e)
               e.info
             when .vk?, .vkflt?, .vkint?, .vkstr?, .vtrue?
               NO_JUMP
             else
               jump_on_cond(e, 0)
             end
        e.f = concat(e.f, pc)
        patch_to_here(e.t)
        e.t = NO_JUMP
      end

      # Codes the test of *e* that jumps when it is true and falls through when false ('luaK_goiffalse').
      private def go_if_false(e : ExpDesc) : Nil
        discharge_vars(e)
        pc = case e.k
             when .vjmp?
               e.info
             when .vnil?, .vfalse?
               NO_JUMP
             else
               jump_on_cond(e, 1)
             end
        e.t = concat(e.t, pc)
        patch_to_here(e.f)
        e.f = NO_JUMP
      end

      # Codes `not e` ('codenot').
      private def code_not(e : ExpDesc) : Nil
        case e.k
        when .vnil?, .vfalse?
          e.k = ExpKind::VTRUE
        when .vk?, .vkflt?, .vkint?, .vkstr?, .vtrue?
          e.k = ExpKind::VFALSE
        when .vjmp?
          negate_condition(e)
        when .vreloc?, .vnonreloc?
          discharge2anyreg(e)
          free_exp(e)
          e.info = code_abc(OpCode::NOT, 0, e.info, 0)
          e.k = ExpKind::VRELOC
        end
        e.f, e.t = e.t, e.f
        remove_values(e.f)
        remove_values(e.t)
      end

      # Returns whether *e* is a short string constant usable as a key operand ('isKstr').
      private def k_str?(e : ExpDesc) : Bool
        e.k.vk? && !e.has_jumps? && e.info <= MAXINDEXRK &&
          (s = @f.k[e.info]).is_a?(Str) && s.short?
      end

      # Returns whether *e* is an integer constant without jumps ('isKint').
      private def k_int?(e : ExpDesc) : Bool
        e.k.vkint? && !e.has_jumps?
      end

      # Returns whether *e* is a non-negative integer constant fitting in argument C ('isCint').
      private def c_int?(e : ExpDesc) : Bool
        k_int?(e) && 0 <= e.ival <= Instr::MAXARG_C
      end

      # Returns whether *e* is an integer constant fitting in signed argument C ('isSCint').
      private def sc_int?(e : ExpDesc) : Bool
        k_int?(e) && FuncState.fits_c?(e.ival)
      end

      # Returns whether *e* fits an sC operand, the operand, and the updated
      # *isfloat* flag ('isSCnumber').
      private def sc_number(e : ExpDesc, isfloat : Int32) : {Bool, Int32, Int32}
        if e.k.vkint?
          i = e.ival
        elsif e.k.vkflt? && (fi = Numbers.float_to_int?(e.nval))
          i = fi
          isfloat = 1
        else
          return {false, 0, isfloat}
        end
        if !e.has_jumps? && FuncState.fits_c?(i)
          {true, i.to_i32 + Instr::OFFSET_SC, isfloat}
        else
          {false, 0, isfloat}
        end
      end

      # Codes 'e:key' ('luaK_self').
      def code_self(e : ExpDesc, key : ExpDesc) : Nil
        exp2anyreg(e)
        ereg = e.info
        free_exp(e)
        base = e.info = @freereg
        e.k = ExpKind::VNONRELOC
        reserve_regs(2)
        if key.strval.short? && exp2k(key)
          code_abck(OpCode::SELF, base, ereg, key.info, 0)
        else
          exp2anyreg(key)
          code_abc(OpCode::MOVE, base + 1, ereg, 0)
          code_abc(OpCode::GETTABLE, base, ereg, key.info)
        end
        free_exp(key)
      end

      # Turns *t* into an indexed expression of kind *k* with key *idx* ('fillidxk').
      private def fill_idxk(t : ExpDesc, idx : Int32, k : ExpKind) : Nil
        t.ind_idx = idx & 0xff
        t.k = k
      end

      # Turns *t* into the indexed expression 't[k]' ('luaK_indexed').
      def indexed(t : ExpDesc, k : ExpDesc) : Nil
        keystr = -1
        keystr = str2k(k) if k.k.vkstr?
        exp2anyreg(t) if t.k.vupval? && !k_str?(k)
        if t.k.vupval?
          t.ind_t = t.info
          fill_idxk(t, k.info, ExpKind::VINDEXUP)
        elsif t.k.vvargvar?
          kreg = exp2anyreg(k)
          t.ind_t = t.var_ridx
          fill_idxk(t, kreg, ExpKind::VVARGIND)
        else
          t.ind_t = t.k.vlocal? ? t.var_ridx : t.info
          if k_str?(k)
            fill_idxk(t, k.info, ExpKind::VINDEXSTR)
          elsif c_int?(k)
            fill_idxk(t, k.ival.to_i32, ExpKind::VINDEXI)
          else
            fill_idxk(t, exp2anyreg(k), ExpKind::VINDEXED)
          end
        end
        t.ind_keystr = keystr
        t.ind_ro = false
      end

      # Returns whether folding *op* on *v1* and *v2* is safe ('validop').
      def self.valid_op?(op : ArithOp, v1 : Value, v2 : Value) : Bool
        case op
        when .band?, .bor?, .bxor?, .shl?, .shr?, .bnot?
          !Numbers.to_integer_ns?(v1).nil? && !Numbers.to_integer_ns?(v2).nil?
        when .div?, .idiv?, .mod?
          v2.is_a?(Int64) ? v2 != 0 : v2.as(Float64) != 0
        else
          true
        end
      end

      # Folds *op* on the constants *e1* and *e2* into *e1*; returns whether it did ('constfolding').
      private def const_folding(op : ArithOp, e1 : ExpDesc, e2 : ExpDesc) : Bool
        return false unless numeral?(e1) && numeral?(e2)
        v1 = numeral_value(e1)
        v2 = numeral_value(e2)
        return false unless FuncState.valid_op?(op, v1, v2)
        case res = Numbers.arith?(op, v1, v2)
        when Int64
          e1.k = ExpKind::VKINT
          e1.ival = res
        when Float64
          return false if res.nan? || res == 0
          e1.k = ExpKind::VKFLT
          e1.nval = res
        else
          return false
        end
        true
      end

      # Returns the opcode for *opr* in the opcode group starting at *base* for *baser* ('binopr2op').
      def self.binopr2op(opr : BinOpr, baser : BinOpr, base : OpCode) : OpCode
        OpCode.new((opr.value.to_i32 - baser.value + base.value).to_u8)
      end

      # Returns the metamethod event of arithmetic or bitwise operator *opr* ('binopr2TM').
      def self.binopr2tm(opr : BinOpr) : Int32
        opr.value.to_i32 - BinOpr::ADD.value + TM_ADD
      end

      # Codes the unary operation *op* on *e* ('codeunexpval').
      private def code_unexpval(op : OpCode, e : ExpDesc, line : Int32) : Nil
        r = exp2anyreg(e)
        free_exp(e)
        e.info = code_abc(op, 0, r, 0)
        e.k = ExpKind::VRELOC
        fix_line(line)
      end

      # Codes binary instruction *op* and its MMBIN companion ('finishbinexpval').
      private def finish_binexpval(e1 : ExpDesc, e2 : ExpDesc, op : OpCode, v2 : Int32,
                                   flip : Int32, line : Int32, mmop : OpCode, event : Int32) : Nil
        v1 = exp2anyreg(e1)
        pc = code_abck(op, 0, v1, v2, 0)
        free_exps(e1, e2)
        e1.info = pc
        e1.k = ExpKind::VRELOC
        fix_line(line)
        code_abck(mmop, v1, v2, event, flip)
        fix_line(line)
      end

      # Codes a binary operation on two registers ('codebinexpval').
      private def code_binexpval(opr : BinOpr, e1 : ExpDesc, e2 : ExpDesc, line : Int32) : Nil
        op = FuncState.binopr2op(opr, BinOpr::ADD, OpCode::ADD)
        v2 = exp2anyreg(e2)
        finish_binexpval(e1, e2, op, v2, 0, line, OpCode::MMBIN, FuncState.binopr2tm(opr))
      end

      # Codes a binary operation with an immediate operand ('codebini').
      private def code_bini(op : OpCode, e1 : ExpDesc, e2 : ExpDesc, flip : Int32, line : Int32, event : Int32) : Nil
        v2 = e2.ival.to_i32 + Instr::OFFSET_SC
        finish_binexpval(e1, e2, op, v2, flip, line, OpCode::MMBINI, event)
      end

      # Codes a binary operation with a constant operand ('codebinK').
      private def code_bink(opr : BinOpr, e1 : ExpDesc, e2 : ExpDesc, flip : Int32, line : Int32) : Nil
        event = FuncState.binopr2tm(opr)
        v2 = e2.info
        op = FuncState.binopr2op(opr, BinOpr::ADD, OpCode::ADDK)
        finish_binexpval(e1, e2, op, v2, flip, line, OpCode::MMBINK, event)
      end

      # Codes an addition or subtraction with the negated immediate of *e2*; returns whether it fits ('finishbinexpneg').
      private def finish_binexpneg(e1 : ExpDesc, e2 : ExpDesc, op : OpCode, line : Int32, event : Int32) : Bool
        return false unless k_int?(e2)
        i2 = e2.ival
        return false unless FuncState.fits_c?(i2) && FuncState.fits_c?(-i2)
        v2 = i2.to_i32
        finish_binexpval(e1, e2, op, -v2 + Instr::OFFSET_SC, 0, line, OpCode::MMBINI, event)
        @f.code[pc - 1] = Instr.set_b(@f.code[pc - 1], v2 + Instr::OFFSET_SC)
        true
      end

      # Codes a binary operation after moving a constant first operand back to a register ('codebinNoK').
      private def code_bin_nok(opr : BinOpr, e1 : ExpDesc, e2 : ExpDesc, flip : Int32, line : Int32) : Nil
        e1.swap(e2) if flip != 0
        code_binexpval(opr, e1, e2, line)
      end

      # Codes an arithmetic operation, using a constant operand when possible ('codearith').
      private def code_arith(opr : BinOpr, e1 : ExpDesc, e2 : ExpDesc, flip : Int32, line : Int32) : Nil
        if numeral?(e2) && exp2k(e2)
          code_bink(opr, e1, e2, flip, line)
        else
          code_bin_nok(opr, e1, e2, flip, line)
        end
      end

      # Codes a commutative operation, swapping a constant first operand ('codecommutative').
      private def code_commutative(op : BinOpr, e1 : ExpDesc, e2 : ExpDesc, line : Int32) : Nil
        flip = 0
        if numeral?(e1)
          e1.swap(e2)
          flip = 1
        end
        if op.add? && sc_int?(e2)
          code_bini(OpCode::ADDI, e1, e2, flip, line, TM_ADD)
        else
          code_arith(op, e1, e2, flip, line)
        end
      end

      # Codes a bitwise operation ('codebitwise').
      private def code_bitwise(opr : BinOpr, e1 : ExpDesc, e2 : ExpDesc, line : Int32) : Nil
        flip = 0
        if e1.k.vkint?
          e1.swap(e2)
          flip = 1
        end
        if e2.k.vkint? && exp2k(e2)
          code_bink(opr, e1, e2, flip, line)
        else
          code_bin_nok(opr, e1, e2, flip, line)
        end
      end

      # Codes an order comparison ('codeorder').
      private def code_order(opr : BinOpr, e1 : ExpDesc, e2 : ExpDesc) : Nil
        ok, im, isfloat = sc_number(e2, 0)
        if ok
          r1 = exp2anyreg(e1)
          r2 = im
          op = FuncState.binopr2op(opr, BinOpr::LT, OpCode::LTI)
        else
          ok, im, isfloat = sc_number(e1, isfloat)
          if ok
            r1 = exp2anyreg(e2)
            r2 = im
            op = FuncState.binopr2op(opr, BinOpr::LT, OpCode::GTI)
          else
            r1 = exp2anyreg(e1)
            r2 = exp2anyreg(e2)
            op = FuncState.binopr2op(opr, BinOpr::LT, OpCode::LT)
          end
        end
        free_exps(e1, e2)
        e1.info = cond_jump(op, r1, r2, isfloat, 1)
        e1.k = ExpKind::VJMP
      end

      # Codes an equality comparison ('codeeq').
      private def code_eq(opr : BinOpr, e1 : ExpDesc, e2 : ExpDesc) : Nil
        e1.swap(e2) unless e1.k.vnonreloc?
        r1 = exp2anyreg(e1)
        ok, im, isfloat = sc_number(e2, 0)
        if ok
          op = OpCode::EQI
          r2 = im
        elsif exp2rk(e2)
          op = OpCode::EQK
          r2 = e2.info
        else
          op = OpCode::EQ
          r2 = exp2anyreg(e2)
        end
        free_exps(e1, e2)
        e1.info = cond_jump(op, r1, r2, isfloat, opr.eq? ? 1 : 0)
        e1.k = ExpKind::VJMP
      end

      # Applies prefix operator *opr* to *e* ('luaK_prefix').
      def prefix(opr : UnOpr, e : ExpDesc, line : Int32) : Nil
        discharge_vars(e)
        case opr
        when .minus?, .bnot?
          ef = ExpDesc.new(ExpKind::VKINT, 0)
          ef.ival = 0_i64
          op = opr.minus? ? ArithOp::UNM : ArithOp::BNOT
          return if const_folding(op, e, ef)
          code_unexpval(OpCode.new((opr.value.to_i32 + OpCode::UNM.value).to_u8), e, line)
        when .len?
          code_unexpval(OpCode::LEN, e, line)
        when .not?
          code_not(e)
        end
      end

      # Processes the first operand of binary operator *op* ('luaK_infix').
      def infix(op : BinOpr, v : ExpDesc) : Nil
        discharge_vars(v)
        case op
        when .and?
          go_if_true(v)
        when .or?
          go_if_false(v)
        when .concat?
          exp2nextreg(v)
        when .add?, .sub?, .mul?, .div?, .idiv?, .mod?, .pow?,
             .band?, .bor?, .bxor?, .shl?, .shr?
          exp2anyreg(v) unless numeral?(v)
        when .eq?, .ne?
          exp2rk(v) unless numeral?(v)
        when .lt?, .le?, .gt?, .ge?
          exp2anyreg(v) unless sc_number(v, 0)[0]
        end
      end

      # Codes a concatenation, merging it with a following CONCAT ('codeconcat').
      private def code_concat(e1 : ExpDesc, e2 : ExpDesc, line : Int32) : Nil
        prev = previous_pc
        if prev >= 0 && Instr.op(ie2 = @f.code[prev]) == OpCode::CONCAT
          n = Instr.b(ie2)
          free_exp(e2)
          @f.code[prev] = Instr.set_b(Instr.set_a(ie2, e1.info), n + 1)
        else
          code_abc(OpCode::CONCAT, e1.info, 2, 0)
          free_exp(e2)
          fix_line(line)
        end
      end

      # Finishes binary operation *opr* ('luaK_posfix').
      def posfix(opr : BinOpr, e1 : ExpDesc, e2 : ExpDesc, line : Int32) : Nil
        discharge_vars(e2)
        if opr <= BinOpr::SHR && const_folding(ArithOp.new(opr.value), e1, e2)
          return
        end
        case opr
        when .and?
          e2.f = concat(e2.f, e1.f)
          e1.copy_from(e2)
        when .or?
          e2.t = concat(e2.t, e1.t)
          e1.copy_from(e2)
        when .concat?
          exp2nextreg(e2)
          code_concat(e1, e2, line)
        when .add?, .mul?
          code_commutative(opr, e1, e2, line)
        when .sub?
          unless finish_binexpneg(e1, e2, OpCode::ADDI, line, TM_SUB)
            code_arith(opr, e1, e2, 0, line)
          end
        when .div?, .idiv?, .mod?, .pow?
          code_arith(opr, e1, e2, 0, line)
        when .band?, .bor?, .bxor?
          code_bitwise(opr, e1, e2, line)
        when .shl?
          if sc_int?(e1)
            e1.swap(e2)
            code_bini(OpCode::SHLI, e1, e2, 1, line, TM_SHL)
          elsif finish_binexpneg(e1, e2, OpCode::SHRI, line, TM_SHL)
            # coded as 'x >> -n'
          else
            code_binexpval(opr, e1, e2, line)
          end
        when .shr?
          if sc_int?(e2)
            code_bini(OpCode::SHRI, e1, e2, 0, line, TM_SHR)
          else
            code_binexpval(opr, e1, e2, line)
          end
        when .eq?, .ne?
          code_eq(opr, e1, e2)
        when .gt?, .ge?
          e1.swap(e2)
          code_order(BinOpr.new((opr.value - BinOpr::GT.value + BinOpr::LT.value).to_u8), e1, e2)
        when .lt?, .le?
          code_order(opr, e1, e2)
        end
      end

      # Changes the line of the last instruction ('luaK_fixline').
      def fix_line(line : Int32) : Nil
        remove_last_line_info
        save_line_info(line)
      end

      # Fills the NEWTABLE instruction at *pc* and its EXTRAARG ('luaK_settablesize').
      def set_table_size(pc : Int32, ra : Int32, asize : Int32, hsize : Int32) : Nil
        extra = asize // (Instr::MAXARG_VC + 1)
        rc = asize % (Instr::MAXARG_VC + 1)
        k = extra > 0 ? 1 : 0
        hsize = hsize != 0 ? Numbers.ceil_log2(hsize.to_u32) + 1 : 0
        @f.code[pc] = Instr.vabck(OpCode::NEWTABLE, ra, hsize, rc, k)
        @f.code[pc + 1] = Instr.iax(OpCode::EXTRAARG, extra)
      end

      # Codes a SETLIST storing *tostore* items after *nelems* ones ('luaK_setlist').
      def set_list(base : Int32, nelems : Int32, tostore : Int32) : Nil
        tostore = 0 if tostore == MULTRET
        if nelems <= Instr::MAXARG_VC
          code_vabck(OpCode::SETLIST, base, tostore, nelems, 0)
        else
          extra = nelems // (Instr::MAXARG_VC + 1)
          nelems %= (Instr::MAXARG_VC + 1)
          code_vabck(OpCode::SETLIST, base, tostore, nelems, 1)
          code_extra_arg(extra)
        end
        @freereg = base + 1
      end

      # Returns the final destination of the jump chain starting at *i* ('finaltarget').
      private def final_target(i : Int32) : Int32
        100.times do
          ins = @f.code[i]
          break unless Instr.op(ins) == OpCode::JMP
          i += Instr.sj(ins) + 1
        end
        i
      end

      # Applies the final adjustments to the code of the function ('luaK_finish').
      def finish : Nil
        p = @f
        p.flag &= ~ProtoFlag::VAHID if p.flag & ProtoFlag::VATAB != 0
        vahid = p.flag & ProtoFlag::VAHID != 0
        code = p.code
        code.size.times do |i|
          ins = code[i]
          case Instr.op(ins)
          when OpCode::RETURN0, OpCode::RETURN1, OpCode::RETURN, OpCode::TAILCALL
            op = Instr.op(ins)
            if op.return0? || op.return1?
              next unless @needclose || vahid
              ins = Instr.set_op(ins, OpCode::RETURN)
            end
            ins = Instr.set_k(ins, 1) if @needclose
            ins = Instr.set_c(ins, p.numparams.to_i32 + 1) if vahid
            code[i] = ins
          when OpCode::GETVARG
            code[i] = Instr.set_op(ins, OpCode::GETTABLE) if p.flag & ProtoFlag::VATAB != 0
          when OpCode::VARARG
            code[i] = Instr.set_k(ins, 1) if p.flag & ProtoFlag::VATAB != 0
          when OpCode::JMP
            fix_jump(i, final_target(i))
          end
        end
      end
    end
  end
end
