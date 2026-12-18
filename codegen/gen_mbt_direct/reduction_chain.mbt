///|
// Charge classifiers, copied actions, slot writes and exits in executable
// AST units. Bound duplication both per head and across the parser.
const REDUCTION_HEAD_LIMIT = 1024

///|
const REDUCTION_TOTAL_LIMIT = 4096

///|
fn Emitter::select_reductions(self : Emitter) -> Emitter {
  let mut remaining = Int32::min(
    REDUCTION_TOTAL_LIMIT,
    self.block_estimates.fold(init=0, (n, cost) => n + cost) / 8,
  )
  let reductions = Map([])
  fn eligible(label : Int32) -> Bool {
    !self.chain_regions || self.control.addresses[label] >= 0
  }
  for head, block in self.program.blocks {
    if remaining == 0 {
      break
    }
    guard eligible(head) && block.terminator is CaseState(_) else { continue }
    let candidate = self.program.reduction_chain(self.flow, head, eligible) catch {
      @direct_ir.InvalidProgram(_) => None
    }
    guard candidate is Some(chain) else { continue }
    // Frame reads cost at least as much as promoted locals. For local
    // parsers we also check the full lexical layout after routing below.
    let cost = emission_cost(self.reduction_shortcut(self, head, chain))
    if cost <= REDUCTION_HEAD_LIMIT && cost <= remaining {
      reductions[head] = chain
      remaining -= cost
    }
  }
  { ..self, reductions, }
}

///|
fn Emitter::local_body(self : Emitter, no_comments : Bool) -> @mbt_ast.Block {
  let plain = { ..self, reductions: Map([]), }
  let original = match self.control.region_control {
    Some(tree) => plain.fused_body(tree, no_comments)
    None => plain.region_body(0, no_comments)
  }
  guard !self.reductions.is_empty() else { return original }
  let control = self.control.reduction_control(self.reductions) catch {
    InvalidControl(_) => return original
  }
  let code = self.structured(control, no_comments)
  let candidate = if control.uses_dispatch() {
    let init : @mbt_ast.Stmt = LetMut("_yy_control", Some(type_("Int")), Int(0))
    { ..code, statements: [init, ..code.statements], }
  } else {
    code
  }
  let size = emission_cost(original)
  if emission_cost(candidate) - size <=
    Int32::min(REDUCTION_TOTAL_LIMIT, size / 8) {
    candidate
  } else {
    original
  }
}

///|
// Visit the nested sets from smallest to largest. Each key appears once and
// maps to the longest prefix it can take. Zero selects the original CFG.
fn[K : Hash + Eq] reduction_classifier(
  value : @mbt_ast.Expr,
  domains : Array[Array[K]],
  pattern : (K) -> @mbt_ast.Pattern,
  exhaustive~ : Bool = false,
) -> @mbt_ast.Expr {
  let seen = Set([])
  let arms = []
  for i = domains.length() - 1; i >= 0; i = i - 1 {
    let patterns = []
    for key in domains[i] {
      if !seen.contains(key) {
        seen.insert(key)
        patterns.push(pattern(key))
      }
    }
    if !patterns.is_empty() {
      let p = if patterns is [one] {
        one
      } else {
        @mbt_ast.Pattern::Or(patterns)
      }
      arms.push((p, value_block(Int(i + 1))))
    }
  }
  if !exhaustive {
    arms.push((Any, value_block(Int(0))))
  }
  Match(value, arms)
}

///|
// The head's locals already own the live-ins. Use SSA temporaries for the
// straight-line path so that all exit arguments are independent of the
// destination slots, even when the edge permutes values or positions.
fn Emitter::reduction_shortcut(
  self : Emitter,
  scoped : Emitter,
  head : Int32,
  chain : @direct_ir.ReductionChain,
  lexical? : (Map[Int32, @control_flow.Transfer], @mbt_ast.Block),
) -> @mbt_ast.Block {
  let exits = chain.exits
  let state = reduction_classifier(
    scoped.register(chain.state),
    exits.map(e => e.states),
    n => Int(n),
  )
  let token = reduction_classifier(
    scoped.cached("token"),
    exits.map(e => e.tokens),
    t => self.token_case_pattern(t, Any),
    exhaustive=exits[0].tokens.length() == self.program.terminal_count + 1,
  )
  let locals = { ..self, slots: Map([]), }
  fn condition(i : Int32) -> @mbt_ast.Expr {
    let state = @mbt_ast.Expr::Binary(Greater, Ident("_yy_chain_state"), Int(i))
    let token = @mbt_ast.Expr::Binary(Greater, Ident("_yy_chain_token"), Int(i))
    // The enclosing branch has already proved any unchanged predicate.
    if i > 0 && exits[i].states.length() == exits[i - 1].states.length() {
      token
    } else if i > 0 && exits[i].tokens.length() == exits[i - 1].tokens.length() {
      state
    } else {
      Binary(And, state, token)
    }
  }
  fn stage(i : Int32) -> @mbt_ast.Block {
    let exit = exits[i]
    let statements = []
    if i == 0 {
      for reg in self.program.blocks[head].parameters {
        if !self.erased_register(reg) {
          statements.push(locals.bind_register(reg, scoped.register(reg)))
        }
      }
    }
    let start = if i == 0 { 0 } else { exits[i - 1].actions.length() }
    for action in exit.actions[start:] {
      guard! action is Action(id, inputs, result)
      statements.append(locals.action_binding(id, inputs, result))
    }
    let finish = []
    let target = exit.edge.target
    for j, param in self.program.blocks[target].parameters {
      if !self.erased_register(param) {
        finish.push(self.store(param, locals.value(exit.edge.arguments[j])))
      }
    }
    if self.chain_regions {
      finish.append(self.exit_region(target))
    } else if lexical is Some((routes, _)) {
      finish.append(ControlLevel::Blocks.transfer(target, routes[target]))
    }
    if i + 1 < exits.length() {
      // A local exit may be fallthrough. Make the continuations exclusive.
      statements.push(
        Eval(If(condition(i + 1), stage(i + 1), Some(body(finish)))),
      )
    } else {
      statements.append(finish)
    }
    body(statements)
  }
  body([
    binding("_yy_chain_state", state),
    binding("_yy_chain_token", token),
    Eval(If(condition(0), stage(0), lexical.map(pair => pair.1))),
  ])
}
