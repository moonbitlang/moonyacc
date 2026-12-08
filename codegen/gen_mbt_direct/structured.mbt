///|
priv enum ControlLevel {
  Blocks
  Regions
}

///|
fn ControlLevel::prefix(self : ControlLevel) -> String {
  match self {
    Blocks => "_yy"
    Regions => "_yy_region"
  }
}

///|
fn ControlLevel::selector(self : ControlLevel) -> String {
  self.prefix() + "_control"
}

///|
fn ControlLevel::scope_name(self : ControlLevel, id : Int32) -> String {
  "\{self.prefix()}_scope_\{id}"
}

///|
fn ControlLevel::loop_name(self : ControlLevel, id : Int32) -> String {
  "\{self.prefix()}_loop_\{id}"
}

///|
fn ControlLevel::transfer(
  self : ControlLevel,
  target : Int32,
  route : @control_flow.Transfer,
) -> Array[@mbt_ast.Stmt] {
  match route {
    Next => []
    Break(scope) => [BreakTo(self.scope_name(scope), None)]
    Continue(loop_) => [ContinueTo(self.loop_name(loop_), [Unit])]
    Enter(scope) =>
      [
        Assign(Ident(self.selector()), Int(target)),
        BreakTo(self.scope_name(scope), None),
      ]
    Dispatch(loop_) =>
      [
        Assign(Ident(self.selector()), Int(target)),
        ContinueTo(self.loop_name(loop_), [Unit]),
      ]
    Exit => abort("unexpected region exit in lexical transfer")
  }
}

///|
/// Both levels use the same lexical control constructs. Run and Select name
/// original blocks at the inner level and logical regions at the outer level.
fn Emitter::structured(
  self : Emitter,
  control : @control_flow.Control,
  no_comments : Bool,
  level~ : ControlLevel = Blocks,
) -> @mbt_ast.Block {
  match control {
    Run(label, routes) =>
      match level {
        Blocks => self.block_body(label, routes, no_comments)
        Regions => self.fused_region(label, routes, no_comments)
      }
    Sequence(nodes) => {
      let statements = []
      for node in nodes {
        let code = self.structured(node, no_comments, level~)
        statements.append(code.statements)
        if code.result is Some(value) {
          statements.push(Eval(value))
        }
      }
      body(statements)
    }
    Scope(id, inner) =>
      body([
        Eval(
          LabelledBlock(
            level.scope_name(id),
            self.structured(inner, no_comments, level~),
          ),
        ),
      ])
    Loop(id, inner) | Dispatch(id, _, inner) =>
      body([
        LabelledLoop(
          level.loop_name(id),
          // A conditionless functional loop has no implicit fallthrough.
          For(
            [("_yy_cycle", Unit)],
            None,
            [],
            self.structured(inner, no_comments, level~),
          ),
        ),
      ])
    Switch(cases) => {
      let arms = cases.map(p => {
        (@mbt_ast.Pattern::Int(p.0), self.structured(p.1, no_comments, level~))
      })
      arms.push((Any, value_block(call("panic", []))))
      value_block(Match(Ident(level.selector()), arms))
    }
    Select(arms) => {
      if arms is [(target, transfer)] {
        return body(level.transfer(target, transfer))
      }
      let selector : @mbt_ast.Expr = match level {
        Regions => Binary(Divide, Ident("_entry"), Int(self.control.stride))
        Blocks if self.region_scope is Some(_) => Ident("_yy_region_entry")
        Blocks => Ident("_entry")
      }
      let cases = arms.map(p => {
        let key = match level {
          Blocks => self.control.address(p.0)
          Regions => p.0
        }
        (@mbt_ast.Pattern::Int(key), body(level.transfer(p.0, p.1)))
      })
      cases.push((Any, value_block(call("panic", []))))
      value_block(Match(selector, cases))
    }
  }
}
