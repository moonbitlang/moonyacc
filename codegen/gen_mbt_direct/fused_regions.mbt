///|
priv struct RegionScope {
  region : Int32
  routes : Map[Int32, @control_flow.Transfer]
}

///|
fn region_end(region : Int32) -> String {
  "_yy_leave_region_\{region}"
}

///|
fn Emitter::fused_body(
  self : Emitter,
  tree : @control_flow.Control,
  no_comments : Bool,
) -> @mbt_ast.Block {
  let statements : Array[@mbt_ast.Stmt] = []
  if self.control.regions.any(r => r.entries.length() > 1) {
    statements.push(
      LetMut("_yy_region_entry", Some(type_("Int")), Ident("_entry")),
    )
  }
  if tree.uses_dispatch() {
    statements.push(
      LetMut(ControlLevel::Regions.selector(), Some(type_("Int")), Int(0)),
    )
  }
  let control = self.structured(tree, no_comments, level=Regions)
  statements.append(control.statements)
  if control.result is Some(value) {
    statements.push(Eval(value))
  }
  // Outer validation proves every path returns, raises or transfers control.
  body(statements, result=call("panic", []))
}

///|
fn Emitter::fused_region(
  self : Emitter,
  region : Int32,
  routes : Map[Int32, @control_flow.Transfer],
  no_comments : Bool,
) -> @mbt_ast.Block {
  let scoped = { ..self, region_scope: Some({ region, routes, }), }
  let code = scoped.region_body(region, no_comments)
  if routes.values().any(r => r is Next) {
    body([Eval(LabelledBlock(region_end(region), code))])
  } else {
    code
  }
}

///|
fn Emitter::exit_region(self : Emitter, target : Int32) -> Array[@mbt_ast.Stmt] {
  let address = self.control.address(target)
  guard self.region_scope is Some(scope) else {
    return [
      ..self.flush_parameters(target),
      ..self.flush_resources(target),
      Return(
        if self.chain_regions {
          call("_yy_region_\{address}", [
            Ident("_env"),
            Binary(Subtract, Ident("_remaining"), Int(1)),
          ])
        } else {
          Int(address)
        },
      ),
    ]
  }
  let dest = self.control.owner[target]
  let entry = if self.control.regions[dest].entries.length() > 1 {
    Some(address)
  } else {
    None
  }
  scope.exit(dest, entry)
}

///|
fn RegionScope::exit(
  self : RegionScope,
  dest : Int32,
  entry : Int32?,
) -> Array[@mbt_ast.Stmt] {
  let statements : Array[@mbt_ast.Stmt] = []
  if entry is Some(address) {
    statements.push(Assign(Ident("_yy_region_entry"), Int(address)))
  }
  match self.routes[dest] {
    // Skip the remaining inner blocks before falling through at the outer level.
    Next => statements.push(BreakTo(region_end(self.region), None))
    route => statements.append(ControlLevel::Regions.transfer(dest, route))
  }
  statements
}
