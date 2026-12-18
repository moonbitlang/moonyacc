///|
/// An optional shortcut over a validated program. The predicates of successive
/// exits are nested. Each exit describes the complete prefix from the head,
/// with operands expressed in terms of head parameters and earlier actions.
pub struct ReductionChain {
  state : Register
  exits : Array[ReductionExit]
}

///|
pub struct ReductionExit {
  states : Array[Int32]
  tokens : Array[Token]
  actions : Array[Instruction]
  edge : Edge
}

///|
// Limit the work of a trial independently of grammar depth. A cycle ends the
// trial before any SSA definition can be encountered a second time.
const REDUCTION_CHAIN_LIMIT = 12

///|
// Keep a shorter prefix only if it covers at least 1/8 more of either
// domain. Round the threshold up for small sets.
fn reduction_exit_useful(before : Int32, after : Int32) -> Bool {
  before - after >= (before + 7) / 8
}

///|
// Along the selected path the cache is already full and the physical stack
// never changes. In particular, no checkpoint, lexer call or pop may be moved
// past a decision. The only permitted read is the known top state.
fn reduction_instruction(instruction : Instruction) -> Bool {
  match instruction {
    EnsureLookahead | RefineLookahead(_) | Bind(_) | Action(_) => true
    Peek(0, { fields: [State], .. }, _) => true
    _ => false
  }
}

///|
fn reduction_arm(body : Body) -> Bool {
  body.terminator is Jump(_) && body.instructions.all(reduction_instruction)
}

///|
// Boyer-Moore majority vote followed by an exact check of the chosen group.
// Inlined reductions often differ only in their fresh register names. Include
// the common prefix so that references to its definitions are compared too.
fn reduction_states(
  block : Block,
  arms : Array[(Int32, Body)],
) -> (Set[Int32], Body)? {
  let mut balance = 0
  let mut candidate = None
  let normalized = arms.map(pair => {
    let branch = pair.1
    let key = if reduction_arm(branch) {
      Some(
        alpha_block({
          ..block,
          instructions: [..block.instructions, ..branch.instructions],
          terminator: branch.terminator,
        }).body,
      )
    } else {
      None
    }
    if balance == 0 {
      candidate = key
    }
    balance += if key == candidate { 1 } else { -1 }
    key
  })
  guard candidate is Some(_) else { return None }
  let states = Set([])
  let mut selected = None
  for i, (state, branch) in arms {
    if normalized[i] == candidate {
      states.insert(state)
      selected = Some(branch)
    }
  }
  guard states.length() > arms.length() / 2 else { return None }
  Some((states, selected.unwrap()))
}

///|
// Token arms are already grouped. Prefer the widest compatible explicit
// arm. A binding pattern must keep the original payload/position binding.
fn reduction_tokens(
  arms : Array[(TokenPattern, Body)],
  domain : Set[Token],
) -> (Set[Token], Body)? {
  let mut largest = 0
  let mut best = None
  for (pattern, branch) in arms {
    if pattern is Tokens(tokens) &&
      tokens.length() > largest &&
      reduction_arm(branch) {
      let live = tokens.filter(t => domain.contains(t))
      if live.length() > largest {
        largest = live.length()
        best = Some((Set(live), branch))
      }
    }
  }
  best
}

///|
fn StackCheckValue::reduction_value(
  self : StackCheckValue,
  top : Register,
) -> Value raise InvalidProgram {
  match self {
    SymParameter(reg) | SymOutput(reg) => Reg(reg)
    SymState(id) => State(id)
    SymPrefixField(0, State, State) => Reg(top)
    _ => raise InvalidProgram("unavailable reduction chain operand")
  }
}

///|
/// Follow consecutive reductions over one cached token and one proven
/// stack-top selector. Replay the original instructions with the stack
/// checker to resolve parallel bindings and preserve effectful actions.
/// Only labels accepted by the layout can serve as independent side exits.
pub fn Program::reduction_chain(
  self : Program,
  flow : StackFlow,
  head : Int32,
  exported : (Int32) -> Bool,
) -> ReductionChain? raise InvalidProgram {
  require(head >= 0 && head < self.blocks.length(), "invalid reduction head")
  let block = self.blocks[head]
  guard block.terminator is CaseState(Reg(top), _) &&
    block.parameters.search(top) is Some(index) &&
    flow.entries.get(head) is Some(Some(entry)) &&
    !entry.empty_token &&
    entry.parameters.get(index) is Some({ depth: Some(0), .. }) else {
    return None
  }
  let machine = StackCheck::new()
  for reg in block.parameters {
    machine.bind_value(reg, SymParameter(reg))
  }
  let mut states = entry.current
  let mut tokens = entry.tokens
  let mut label = head
  let mut tested_token = false
  let visited = Set([])
  let actions = []
  let exits : Array[ReductionExit] = []
  for _ in 0..<REDUCTION_CHAIN_LIMIT {
    visited.insert(label)
    let block = self.blocks[label]
    guard block.instructions.all(reduction_instruction) else { break }
    for instruction in block.instructions {
      machine.instruction(instruction)
    }
    let branch = match block.terminator {
      CaseState(value, arms) => {
        guard machine.value(value).reduction_value(top) == Reg(top) &&
          reduction_states(block, arms) is Some((allowed, branch)) else {
          break
        }
        states = intersect_states(states, allowed)
        branch
      }
      CaseToken(arms, _) => {
        guard reduction_tokens(arms, tokens) is Some((allowed, branch)) else {
          break
        }
        tokens = allowed
        tested_token = true
        branch
      }
      Jump(edge) => Body::jump(edge)
      _ => break
    }
    guard branch.terminator is Jump(edge) &&
      !visited.contains(edge.target) &&
      !states.is_empty() &&
      !tokens.is_empty() else {
      break
    }
    for instruction in branch.instructions {
      machine.instruction(instruction)
    }
    for event in machine.trace {
      match event {
        CallAction(id, values, result) =>
          actions.push(
            Instruction::Action(
              id,
              values.map(v => v.reduction_value(top)),
              result,
            ),
          )
        ReadLookahead | CheckPeek(0, _) => ()
        _ => return None
      }
    }
    machine.trace.clear()
    label = edge.target
    let parameters = self.blocks[label].parameters
    machine.bind(parameters.mapi((i, r) => (r, edge.arguments[i])))
    if tested_token &&
      actions.length() >= 2 &&
      visited.length() >= 3 &&
      exported(label) {
      let args = parameters.map(r => machine.value(Reg(r)).reduction_value(top))
      // If the next guard admits almost all of the same inputs, keep just
      // its longer prefix. Other inputs can still take the original path.
      // Decide this before building the augmented lexical graph so every
      // additional transfer has a corresponding emitted branch.
      if exits.last() is Some(previous) &&
        !reduction_exit_useful(previous.states.length(), states.length()) &&
        !reduction_exit_useful(previous.tokens.length(), tokens.length()) {
        ignore(exits.pop())
      }
      exits.push({
        states: states.to_array(),
        tokens: tokens.to_array(),
        actions: actions.copy(),
        edge: { target: label, arguments: args, },
      })
    }
  }
  guard !exits.is_empty() else { return None }
  Some({ state: top, exits, })
}
