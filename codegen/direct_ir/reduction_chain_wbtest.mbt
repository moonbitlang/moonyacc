///|
// The fixture reaches block 3 with one of two exposed predecessor states.
// Distinct SSA names on the two arms carry identical reductions.
fn chain_fixture() -> (Program, StackKnowledge) {
  let (program, knowledge) = specialization_fixture()
  let unit = program.symbols[3].type_
  let base = { ..check_block([], [], []), lookahead: Present, }
  let top = program.blocks[3].parameters[0]
  let first = check_reg(5, Semantic(unit))
  let second = check_reg(6, Semantic(unit))
  let peek = check_reg(7, State)
  let state = check_reg(8, State)
  let a = check_reg(9, Semantic(unit))
  let b = check_reg(10, Semantic(unit))
  let x = check_reg(11, Semantic(unit))
  let y = check_reg(12, Semantic(unit))
  let result = check_reg(13, Semantic(unit))
  let stop : Body = { instructions: [], terminator: Stop, }
  fn enter(id : Int32) -> Body {
    let value = check_reg(id, Semantic(unit))
    {
      instructions: [Action(0, [], value)],
      terminator: Jump({ target: 4, arguments: [Reg(value)], }),
    }
  }
  let forward = Body::jump({ target: 6, arguments: [Reg(b), Reg(a)], })
  let blocks = program.blocks[:3].to_owned()
  blocks.append([
    {
      ..base,
      parameters: [top],
      terminator: CaseState(Reg(top), [(1, enter(3)), (2, enter(4))]),
    },
    {
      ..base,
      parameters: [first],
      instructions: [EnsureLookahead],
      terminator: CaseToken(
        [
          (
            Tokens([Terminal(1), EndOfInput]),
            {
              instructions: [
                Action(1, [Reg(first)], second),
                Peek(0, { symbol: None, fields: [State], }, [Some(peek)]),
              ],
              terminator: Jump({
                target: 5,
                arguments: [Reg(peek), Reg(first), Reg(second)],
              }),
            },
          ),
        ],
        stop,
      ),
    },
    {
      ..base,
      parameters: [state, a, b],
      terminator: CaseState(Reg(state), [(1, forward), (2, forward)]),
    },
    {
      ..base,
      parameters: [x, y],
      terminator: CaseToken(
        [
          (
            Tokens([Terminal(1)]),
            {
              instructions: [Action(1, [Reg(x)], result)],
              terminator: Jump({ target: 7, arguments: [Reg(result), Reg(y)], }),
            },
          ),
        ],
        stop,
      ),
    },
    {
      ..base,
      parameters: [check_reg(14, Semantic(unit)), check_reg(15, Semantic(unit))],
      terminator: Stop,
    },
  ])
  let action = { ..program.actions[0], inputs: [Value(0, unit)], }
  ({ ..program, blocks, actions: [program.actions[0], action], }, knowledge)
}

///|
test "reduction prefixes preserve action order, edge operands and cached end of input" {
  let (source, knowledge) = chain_fixture()
  source.validate()
  let flow = source.stack_flow(knowledge)
  guard source.reduction_chain(flow, 3, _ => true)
    is Some({ exits: [short, long], .. }) else {
    fail("missing reduction exits")
  }
  assert_true(Set(short.states) == Set([1, 2]))
  assert_true(Set(short.tokens) == Set([Terminal(1), EndOfInput]))
  assert_true(long.tokens == [Terminal(1)])
  guard long.actions
    is [Action(0, [], first), Action(1, [arg], second), Action(1, [next], last)] else {
    fail("lost actions")
  }
  assert_true(arg == Reg(first) && next == Reg(second))
  assert_true(short.actions == long.actions[:2].to_owned())
  assert_eq(short.edge.target, 6)
  assert_true(short.edge.arguments == [Reg(second), Reg(first)])
  assert_eq(long.edge.target, 7)
  assert_true(long.edge.arguments == [Reg(last), Reg(first)])
  assert_true(
    source.reduction_chain(flow, 3, n => n == 6) is Some({ exits: [_], .. }),
  )
  assert_true(source.reduction_chain(flow, 3, _ => false) is None)
}

///|
test "reduction chains stop at effects, cycles and unproved selectors" {
  let (source, knowledge) = chain_fixture()
  let flow = source.stack_flow(knowledge)
  let entry = flow.entries[3].unwrap()
  for
    weakened in [
      { ..entry, empty_token: true, },
      { ..entry, parameters: [{ ..entry.parameters[0], depth: None, }], },
    ] {
    let entries = flow.entries.copy()
    entries[3] = Some(weakened)
    assert_true(
      source.reduction_chain({ ..flow, entries, }, 3, _ => true) is None,
    )
  }
  let block = source.blocks[4]
  for
    barrier in [
      checkpoint_pop(),
      checkpoint_push(),
      SaveErrorSnapshot([]),
      LoadLookahead,
      ConsumeLookahead,
      ReadPreviousPosition(0, check_reg(16, Position)),
    ] {
    source.blocks[4] = { ..block, instructions: [barrier], }
    assert_true(source.reduction_chain(flow, 3, _ => true) is None)
  }
  guard! block.terminator is CaseToken([(_, body)], fallback)
  let pattern = TokenPattern::BindToken(
    1,
    check_reg(16, block.parameters[0].type_),
    check_reg(17, Position),
    check_reg(18, Position),
  )
  source.blocks[4] = {
    ..block,
    terminator: CaseToken([(pattern, body)], fallback),
  }
  assert_true(source.reduction_chain(flow, 3, _ => true) is None)
  source.blocks[4] = block
  guard! source.blocks[5].terminator is CaseState(_, arms)
  source.blocks[5] = {
    ..source.blocks[5],
    terminator: CaseState(State(1), arms),
  }
  assert_true(source.reduction_chain(flow, 3, _ => true) is None)
  let back : Edge = {
    target: 3,
    arguments: [Reg(source.blocks[5].parameters[0])],
  }
  source.blocks[5] = { ..source.blocks[5], terminator: Jump(back), }
  assert_true(source.reduction_chain(flow, 3, _ => true) is None)
}

///|
test "reduction chains distinguish same-shape arms with different actions" {
  let (source, knowledge) = chain_fixture()
  let flow = source.stack_flow(knowledge)
  guard! source.blocks[3].terminator is CaseState(_, arms)
  let (_, branch) = arms[1]
  guard! branch.instructions is [Action(0, [], result)]
  let changed = { ..branch, instructions: [Action(2, [], result)], }
  source.actions.push(source.actions[0])
  arms[1] = (2, changed)
  source.validate()
  assert_true(source.reduction_chain(flow, 3, _ => true) is None)
}
