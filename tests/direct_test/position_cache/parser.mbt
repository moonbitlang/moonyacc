///|
pub(all) enum Token {
  VALUE
  EOF
}

///|
pub fn Token::kind(self : Token) -> TokenKind {
  match self {
    VALUE => TK_VALUE
    EOF => TK_EOF
  }
}

///|
pub(all) enum TokenKind {
  TK_VALUE
  TK_EOF
}

///|
#deprecated("Use Show::output or Show::to_string instead")
#doc(hidden)
pub extend TokenKind with Show::{output, to_string}

///|
pub impl Show for TokenKind with fn output(self, logger) {
  Logger::write_string(
    logger,
    match self {
      TK_VALUE => "VALUE"
      TK_EOF => "EOF"
    }
  )
}

///|
#deprecated("Use Debug::to_repr instead")
#doc(hidden)
pub extend TokenKind with Debug::{to_repr}

///|
pub impl Debug for TokenKind with fn to_repr(self) {
  match self {
    TK_VALUE => Repr("VALUE")
    TK_EOF => Repr("EOF")
  }
}

///|
pub suberror ParseError {
  UnexpectedToken(Token, ((Int, Int), (Int, Int)), Array[TokenKind])
  UnexpectedEndOfInput((Int, Int), Array[TokenKind])
}

///|
// file:///./parser.mbty
// 5|       here VALUE here EOF { [$1, $startpos($2), $endpos($2), $3, $startpos($4), $endpos($4)]}
fn yy_action_1(
  _before_rhs : (Int, Int), _end_0 : (Int, Int), _start_0 : (Int, Int),
  _start_1 : (Int, Int), _end_1 : (Int, Int)
) -> Array[(Int, Int)] {
  let _sub_action_0_result = yy_action_0(_before_rhs)
  let _sub_action_1_result = yy_action_0(_end_0)
  let _dollar1 = _sub_action_0_result
  let _start_pos_of_item1 = _start_0
  let _end_pos_of_item1 = _end_0
  let _dollar3 = _sub_action_1_result
  let _start_pos_of_item3 = _start_1
  let _end_pos_of_item3 = _end_1
  ({();  [_dollar1, _start_pos_of_item1, _end_pos_of_item1, _dollar3, _start_pos_of_item3, _end_pos_of_item3]
  })
}

///|
// file:///./parser.mbty
// 6|                            { $endpos}
fn yy_action_0(_before_rhs : (Int, Int)) -> (Int, Int) {
  let _end_pos = _before_rhs
  ({();  _end_pos
  })
}

///|
priv enum YYResult {
  YYAccept_0(Array[(Int, Int)])
}

///|
fn yy_parse(
  tokens : Array[(Token, (Int, Int), (Int, Int))], _entry : Int,
  initial_state : Int, initial_pos? : (Int, Int)
) -> YYResult raise ParseError {
  let mut cursor = 0
  let initial_position = initial_pos.unwrap_or_else(() => tokens[0].1)
  let mut error_depth : Int = 0
  let mut error_suffix_0 : Int = 0
  let mut _yy_token_token : Token? = None
  let mut _yy_token_start : (Int, Int) = initial_position
  let mut _yy_token_end : (Int, Int) = initial_position
  // run state 0
  ({
    ()
    if cursor < tokens.length() {
      let (token, sp, ep) = tokens[cursor]
      cursor += 1
      _yy_token_token = Some(token)
      _yy_token_start = sp
      _yy_token_end = ep
    } else {
      _yy_token_token = None
      _yy_token_start = _yy_token_end
    }
  })
  match _yy_token_token {
    Some(VALUE) =>
      ({
        ()
        let _yy_r23 = _yy_token_start
        let _yy_r24 = _yy_token_end
        _yy_token_token = None
        error_suffix_0 = 2
        error_depth = 1
        ({
          ()
          if cursor < tokens.length() {
            let (token, sp, ep) = tokens[cursor]
            cursor += 1
            _yy_token_token = Some(token)
            _yy_token_start = sp
            _yy_token_end = ep
          } else {
            _yy_token_token = None
            _yy_token_start = _yy_token_end
          }
        })
        match _yy_token_token {
          Some(EOF) =>
            ({
              ()
              let _yy_r33 = _yy_token_start
              let _yy_r34 = _yy_token_end
              _yy_token_token = None
              let _yy_r44 = initial_position
              let _yy_r45 = yy_action_1(
                _yy_r44, _yy_r24, _yy_r23, _yy_r33, _yy_r34
              )
              let _yy_bind0 = _yy_r45
              let _yy_r46 = _yy_bind0
              return YYAccept_0(_yy_r46)
            })
          _ =>
            ({
              ()
            })
        }
      })
    _ =>
      ({
        ()
      })
  }
  _yy_error(
    ({
      ()
      let mut _yy_error_states = @list.List([initial_state])
      if error_depth > 0 {
        _yy_error_states = @list.cons(error_suffix_0, _yy_error_states)
      }
      _yy_error_states
    }), _yy_token_token, (_yy_token_start, _yy_token_end)
  )
  panic()
}

///|
pub fn spans(
  tokens : Array[(Token, (Int, Int), (Int, Int))], initial_pos? : (Int, Int)
) -> Array[(Int, Int)] raise ParseError {
  match yy_parse(tokens, 0, 0, initial_pos?) {
    YYAccept_0(result) => result
  }
}

///|
let yy_diag_rows : FixedArray[Int] = [0, -2, 5, -7]

///|
let yy_diag_data : FixedArray[Int] = [2, 1, 4, 3, 3, 1, 2, 5]

///|
let yy_diag_reductions : FixedArray[(Int, Int)] = [(2, 3)]

///|
fn yy_diag_lookup(state : Int, symbol : Int) -> Int {
  let row = yy_diag_rows[state]
  if row < 0 {
    return -row - 1
  }
  for lo = 0, hi = yy_diag_data[row]; lo < hi {
    let mid = lo + (hi - lo) / 2
    let entry = row + 1 + mid * 2
    let key = yy_diag_data[entry]
    if symbol < key {
      continue lo, mid
    }
    if symbol > key {
      continue mid + 1, hi
    }
    return yy_diag_data[entry + 1]
  }
  0
}

///|
fn yy_diagnostic(state : Int, symbol : Int) -> (Int, Int, Int) {
  let code = yy_diag_lookup(state, symbol)
  match code {
    0 => (0, 0, 0)
    1 => (1, 0, 0)
    _ =>
      if code < 6 {
        (2, code - 2, 0)
      } else {
        let (count, lhs) = yy_diag_reductions[code - 6]
        (3, count, lhs)
      }
  }
}

///|
let yy_terminals : ReadOnlyArray[(Int, TokenKind)] = [
  (1, TK_VALUE), (2, TK_EOF)
]

///|
fn yy_expected(stack : @list.List[Int], terminal : Int) -> Bool {
  for stack = stack, symbol = terminal {
    guard stack is More(state, ..) else {
      return false
    }
    let (kind, arg, lhs) = yy_diagnostic(state, symbol)
    match kind {
      0 =>
        ({
          ()
          return false
        })
      1 =>
        ({
          ()
          return true
        })
      2 =>
        ({
          ()
          if symbol == terminal {
            return true
          }
          continue @list.cons(arg, stack), terminal
        })
      3 =>
        ({
          ()
          continue stack.drop(arg), lhs
        })
      _ => panic()
    }
  }
}

///|
fn _yy_error(
  stack : @list.List[Int], token : Token?, loc : ((Int, Int), (Int, Int))
) -> Unit raise ParseError {
  let expected = []
  for i in 0..<yy_terminals.length() {
    let (symbol, kind) = yy_terminals[i]
    if yy_expected(stack, symbol) {
      expected.push(kind)
    }
  }
  match token {
    None =>
      ({
        ()
        raise UnexpectedEndOfInput(loc.1, expected)
      })
    Some(token) =>
      ({
        ()
        raise UnexpectedToken(token, loc, expected)
      })
  }
}
