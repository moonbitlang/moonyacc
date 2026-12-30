///|
fn Emitter::block_body(
  self : Emitter,
  label : Int32,
  routes : Map[Int32, @control_flow.Transfer],
  no_comments : Bool,
) -> @mbt_ast.Block {
  let block = self.program.blocks[label]
  let scoped = if self.resources is Some(plan) &&
    self.resource_entry_writes.get(label) is Some(before) {
    // Include all writes in this extended block, so branch-local helper calls
    // and exits are safe without path-specific mutable emitter state.
    {
      ..self,
      resource_written: resource_union(before, plan.effects[label].writes),
    }
  } else {
    self
  }
  let statements : Array[@mbt_ast.Stmt] = []
  if !no_comments {
    let comment = match block.origin {
      Run(state) => Some("run state \{state}")
      Reduce(production) => {
        let action = self.program.actions[production]
        let rhs = action.rhs
          .map(id => " \{self.program.symbols[id].name}")
          .join("")
        Some("reduce \{self.program.symbols[action.lhs].name} ->\{rhs}")
      }
      Goto(symbol) => Some("goto \{self.program.symbols[symbol].name}")
      Helper => None
    }
    if comment is Some(comment) {
      statements.push(Comment(comment))
    }
  }
  let (code, checkpoint) = scoped.block_instructions(
    block,
    self.checkpoints.entry(label),
  )
  statements.append(code)
  let finish = scoped.terminator(block.terminator, routes, checkpoint)
  statements.append(finish.statements)
  let original = @mbt_ast.Block::{ statements, result: finish.result, }
  if !self.chain_regions && self.reductions.get(label) is Some(chain) {
    self.reduction_shortcut(self, label, chain, lexical=(routes, original))
  } else {
    original
  }
}

///|
// A chain executes at most this many regions before resuming in the driver.
// The bound holds even on targets without tail calls.
const REGION_CHAIN_LIMIT = 128

///|
const REGION_ACCEPT = -1

///|
const REGION_REJECT = -2

///|
/// Split O2 parsers return here at chain boundaries, acceptance or failure.
fn Emitter::region_dispatch(self : Emitter) -> @mbt_ast.Stmt {
  let arms = self.control.regions.mapi((index, _) => {
    let arg : @mbt_ast.Expr = if self.chain_regions {
      Int(REGION_CHAIN_LIMIT)
    } else {
      Ident("pc")
    }
    (
      @mbt_ast.Pattern::Int(index),
      value_block(call("_yy_region_\{index}", [Ident("_env"), arg])),
    )
  })
  arms.push((Any, value_block(call("panic", []))))
  let finish : Array[@mbt_ast.Stmt] = []
  if self.chain_regions && !self.region_errors.is_empty() {
    finish.push(
      Eval(
        If(
          Binary(Equal, Ident("next"), Int(REGION_REJECT)),
          body([Return(call("yy_stop", [Ident("_env")]))]),
          None,
        ),
      ),
    )
  }
  finish.push(Return(dot_call(self.machine("_yy_result"), "unwrap", [])))
  let selector : @mbt_ast.Expr = if self.chain_regions {
    Ident("pc")
  } else {
    Binary(Divide, Ident("pc"), Int(self.control.stride))
  }
  For(
    [("pc", Ident("_entry"))],
    None,
    [],
    body([
      binding("next", Match(selector, arms)),
      Eval(If(Binary(Less, Ident("next"), Int(0)), body(finish), None)),
      Continue([Ident("next")]),
    ]),
  )
}

///|
fn Emitter::region_body(
  self : Emitter,
  region : Int32,
  no_comments : Bool,
) -> @mbt_ast.Block {
  self.render_region(
    region,
    no_comments,
    self.resource_regions.get(region).unwrap_or(RegionalResources::empty()),
  )
}

///|
fn Emitter::render_region(
  self : Emitter,
  region : Int32,
  no_comments : Bool,
  resources : RegionalResources,
) -> @mbt_ast.Block {
  let control = self.control.regions[region].control
  let statements = []
  let scoped = if self.uses_context() {
    let slots = self.regional_slots(region)
    statements.append(self.region_locals(slots))
    if self.resources is Some(plan) {
      statements.append(plan.declarations(resources))
    }
    {
      ..self,
      local_slots: slots.used,
      resource_locals: resources.used,
      resource_written: resources.written,
      resource_entry_writes: match self.resources {
        // With no promoted locals, helpers and exits already see every write.
        Some(plan) if !resources.used.is_empty() =>
          plan.written_before(self.control.regions[region].members)
        _ => Map([])
      },
    }
  } else {
    self
  }
  if self.chain_regions {
    let head = self.control.regions[region].entries[0]
    if self.reductions.get(head) is Some(chain) {
      let shortcut = self.reduction_shortcut(scoped, head, chain)
      statements.append(shortcut.statements)
    }
  }
  if control.uses_dispatch() {
    statements.push(
      @mbt_ast.Stmt::LetMut("_yy_control", Some(type_("Int")), Int(0)),
    )
  }
  let code = scoped.structured(control, no_comments)
  statements.append(code.statements)
  { statements, result: code.result, }
}

///|
fn Emitter::region_item(
  self : Emitter,
  region : Int32,
  no_comments : Bool,
) -> @mbt_ast.Item {
  let arg = if self.chain_regions { "_remaining" } else { "_entry" }
  let code = self.region_body(region, no_comments)
  let code = if self.chain_regions {
    guard! self.control.stride == 1
    // Yield before loading (and clearing) any live-ins. A single-entry
    // region can resume from its number alone.
    let bounce : @mbt_ast.Stmt = Eval(
      If(
        Binary(Equal, Ident("_remaining"), Int(0)),
        body([Return(Int(region))]),
        None,
      ),
    )
    { ..code, statements: [bounce, ..code.statements], }
  } else {
    code
  }
  @mbt_ast.item(
    Function(
      @mbt_ast.function(
        "_yy_region_\{region}",
        [typed("_env", type_("YYContext")), typed(arg, type_("Int"))],
        code,
        result=type_("Int"),
        effect=if !self.chain_regions && self.region_errors.contains(region) {
          Raises(type_("ParseError"))
        } else {
          Default
        },
      ),
    ),
    attributes=[{ name: "inline", arguments: [Positional(Ident("never"))], }],
  )
}
