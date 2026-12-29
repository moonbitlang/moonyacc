///|
test "nullable spans use the preceding position even with a later lookahead" {
  let input = [(VALUE, (2, 3), (2, 8)), (EOF, (4, 1), (4, 2))]
  let expected = [(1, 7), (2, 3), (2, 8), (2, 8), (4, 1), (4, 2)]
  assert_eq(spans(input, initial_pos=(1, 7)), expected)
  expected[0] = (2, 3)
  assert_eq(spans(input), expected)
}

///|
test "physical end of input uses the initial or last consumed position" {
  try spans([], initial_pos=(3, 5)) catch {
    UnexpectedEndOfInput((3, 5), [TK_VALUE]) => ()
    _ => fail("wrong empty input position")
  } noraise {
    _ => fail("accepted empty input")
  }
  try spans([(VALUE, (5, 1), (5, 9))], initial_pos=(3, 5)) catch {
    UnexpectedEndOfInput((5, 9), [TK_EOF]) => ()
    _ => fail("lost the end of the consumed token")
  } noraise {
    _ => fail("accepted missing EOF")
  }
}

///|
test "an unexpected token reports its own span, including a grammar EOF" {
  try spans([(EOF, (9, 1), (9, 3))], initial_pos=(1, 5)) catch {
    UnexpectedToken(EOF, ((9, 1), (9, 3)), [TK_VALUE]) => ()
    _ => fail("confused EOF with physical end of input")
  } noraise {
    _ => fail("accepted premature EOF")
  }
  try spans([(VALUE, (1, 1), (1, 3)), (VALUE, (7, 2), (7, 6))]) catch {
    UnexpectedToken(VALUE, ((7, 2), (7, 6)), [TK_EOF]) => ()
    _ => fail("reported a stale token span")
  } noraise {
    _ => fail("accepted a second value")
  }
}
