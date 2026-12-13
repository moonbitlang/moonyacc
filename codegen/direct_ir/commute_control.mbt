///|
fn PushCommuter::inline_target(
  self : PushCommuter,
  edge : Edge,
  env : PushEnv,
  path : Set[Int32],
) -> Block? {
  if path.contains(edge.target) {
    return None
  }
  let target = self.program.blocks[edge.target]
  match target.hint {
    NoHint =>
      if self.run_budget is None ||
        !(target.origin is Run(_)) ||
        env.pushes.is_empty() ||
        path.length() > RUN_COPY_DEPTH {
        return None
      }
    IfCells(count) if count > 0 && env.pushes.is_empty() => return None
    _ => ()
  }
  if self.run_budget is Some(budget) && !budget.spend(edge.target) {
    return None
  }
  let copy = self.supply.clone_block(target)
  if target.hint is IfKnownState {
    let trial = env.copy()
    trial.bind(copy.parameters.mapi((i, p) => (p, edge.arguments[i])))
    guard copy.instructions.is_empty() &&
      copy.terminator is CaseState(selector, _) &&
      trial.value(selector) is State(_) else {
      return None
    }
  }
  Some(copy)
}

///|
fn PushCommuter::finish(
  self : PushCommuter,
  term : Terminator,
  env : PushEnv,
  path : Set[Int32],
) -> Commuted {
  let before = { instructions: [], terminator: term, }
  match term {
    Jump(edge) => {
      if self.inline_target(edge, env, path) is Some(target) {
        let path = path.copy()
        path.insert(edge.target)
        let bindings = Bind(
          target.parameters.mapi((i, reg) => (reg, edge.arguments[i])),
        )
        let trial = target.hint is NoHint
        let result = self.body(
          {
            instructions: [bindings, ..target.instructions],
            terminator: target.terminator,
          },
          if trial {
            env.copy()
          } else {
            env
          },
          path,
        )
        if !trial {
          return result
        }
        // A shared run must eliminate a push which was live at this edge.
        // Charge its entire retained body, including copies in token arms.
        if result.absorbed > 0 &&
          specialization_cost(result.after) <=
          RUN_COPY_PER_CELL * result.absorbed {
          return { ..result, crossed_run: true, }
        }
      }
      {
        before,
        after: {
          instructions: [],
          terminator: term.map_values(v => env.value(v)),
        },
        absorbed: 0,
        crossed_run: false,
      }
    }
    CaseState(value, arms) => {
      if env.value(value) is State(state) {
        for (key, body) in arms {
          if key == state {
            let result = self.body(body, env, path)
            let before_arms = arms.map(p => {
              (p.0, if p.0 == state { result.before } else { p.1 })
            })
            return {
              ..result,
              before: {
                instructions: [],
                terminator: CaseState(value, before_arms),
              },
            }
          }
        }
      }
      // Unknown state cases remain shared and small, as in StackLang.
      {
        before,
        after: {
          instructions: [],
          terminator: term.map_values(v => env.value(v)),
        },
        absorbed: 0,
        crossed_run: false,
      }
    }
    CaseToken(arms, fallback) => self.token_cases(arms, fallback, env, path)
    Return(_) | Stop | Unreachable =>
      {
        before,
        after: {
          instructions: [],
          terminator: term.map_values(v => env.value(v)),
        },
        absorbed: 0,
        crossed_run: false,
      }
  }
}

///|
fn PushCommuter::token_cases(
  self : PushCommuter,
  arms : Array[(TokenPattern, Body)],
  fallback : Body,
  env : PushEnv,
  path : Set[Int32],
) -> Commuted {
  let branches = arms.map(p => self.body(p.1, env.copy(), path.copy()))
  let default_ = self.body(fallback, env.copy(), path.copy())
  let mut absorbed = default_.absorbed
  for branch in branches {
    absorbed = Int32::max(absorbed, branch.absorbed)
  }
  let n = env.pushes.length()
  fn pad(branch : Commuted) -> Body {
    materialize(env.pushes[n - absorbed:n - branch.absorbed], branch.after)
  }
  {
    before: {
      instructions: [],
      terminator: CaseToken(
        arms.mapi((i, p) => (p.0, branches[i].before)),
        default_.before,
      ),
    },
    after: {
      instructions: [],
      terminator: CaseToken(
        arms.mapi((i, p) => (p.0, pad(branches[i]))),
        pad(default_),
      ),
    },
    absorbed,
    crossed_run: self.run_budget is Some(_) &&
    (default_.crossed_run || branches.any(b => b.crossed_run)),
  }
}

///|
/// Move PUSH trains through extended basic blocks, canceling matching POPs and
/// padding token branches only where materialization is still required.
pub fn Program::commute_pushes(
  self : Program,
  knowledge : StackKnowledge,
) -> Program raise InvalidProgram {
  self.commute(knowledge, None).unwrap_or(self)
}

///|
fn Program::commute(
  self : Program,
  knowledge : StackKnowledge,
  run_budget : RunBudget?,
) -> Program? raise InvalidProgram {
  let pass = PushCommuter::{
    program: self,
    supply: RegisterSupply::new(self),
    run_budget,
  }
  let incoming = self.stack_flow(knowledge).entries
  let mut changed = false
  let blocks = self.blocks.mapi((label, block) => {
    if run_budget is Some(budget) && budget.remaining == 0 {
      return block
    }
    let state = match incoming[label] {
      Some(entry) if entry.current.length() == 1 => entry.current.iter().next()
      _ => None
    }
    let env = PushEnv::{
      pushes: [],
      aliases: Map([]),
      prefix_state: state.map(s => Value::State(s)),
    }
    let result = pass.body(
      { instructions: block.instructions, terminator: block.terminator, },
      env,
      Set([label]),
    )
    if run_budget is Some(_) && !result.crossed_run {
      return block
    }
    changed = true
    require(
      result.absorbed == 0,
      "unbalanced push commutation at block \{label}",
    )
    let before = {
      ..block,
      instructions: result.before.instructions,
      terminator: result.before.terminator,
    }
    let after = {
      ..block,
      instructions: result.after.instructions,
      terminator: result.after.terminator,
    }
    require(
      check_stack_rewrite(before, after, incoming_state?=state),
      "invalid push commutation at block \{label}",
    )
    after
  })
  if run_budget is Some(_) && !changed {
    return None
  }
  let program = Program::{ ..self, blocks, }.compact()
  program.validate()
  Some(program)
}

///|
/// Try cross-run push commutation on a cleaned CFG. The emitter compares
/// the resulting layout against the already selected O2 parser.
pub fn Program::commute_run_pushes(
  self : Program,
  knowledge : StackKnowledge,
  positions~ : Bool,
) -> PreparedProgram? raise InvalidProgram {
  let budget : RunBudget = {
    costs: self.blocks.map(block_specialization_size),
    remaining: RUN_COPY_WORK,
  }
  guard self.commute(knowledge, Some(budget)) is Some(program) else {
    return None
  }
  let program = program
    .prune_control(knowledge)
    .prune_registers(knowledge, positions~)
    .inline_blocks(cautious=false)
    .discard_unobserved_snapshots()
  Some(program.prepare_emission(knowledge, positions~))
}
