///|
// Compare against the actual lowered declarations and helper protocol.
// Read-modify-write has one field expression but two frame accesses.
test "promotion deltas agree with emission and share the helper binding" {
  let analyzer = resource_fixture()
  analyzer.helpers["touch"] = {
    ..no_resource_effect,
    reads: Set([0, 1]),
    writes: Set([0]),
  }
  fn operations(locals : Set[Int32]) -> Array[@mbt_ast.Stmt] {
    fn field(id : Int32) -> @mbt_ast.Expr {
      if locals.contains(id) {
        Ident(resource_local(id))
      } else {
        analyzer.catalog.stored(id)
      }
    }
    let statements : Array[@mbt_ast.Stmt] = [
      Augment(field(0), Add, Int(1)),
      Assign(field(1), Bool(true)),
    ]
    for _ in 0..<6 {
      statements.push(Eval(field(0)))
    }
    for _ in 0..<2 {
      statements.push(Eval(field(1)))
    }
    statements
  }
  let effect = analyzer.block(
    body([..operations(Set([])), Eval(call("touch", [Ident("_env")]))]),
  )
  let plan = ResourcePlan::solve(
    analyzer.catalog,
    analyzer.helpers,
    [effect],
    [analyzer.usage],
    [[]],
  )
  let scope : RegionalResources = {
    used: Set([0, 1]),
    incoming: plan.live[0],
    written: effect.writes,
  }
  fn measure(locals : Set[Int32]) -> (Int32, Int32) {
    let block = body(
      [
        ..plan.declarations({ ..scope, used: locals, }),
        ..operations(locals),
        Eval(plan.invoke("touch", locals, scope.written)),
      ],
    )
    let actual = resource_fixture()
    actual.helpers["touch"] = analyzer.helpers["touch"]
    ignore(actual.block(block))
    guard! actual.supported
    let mut accesses = 0
    for _, usage in actual.usage.fields {
      accesses += usage.accesses
    }
    (emission_cost(block), accesses)
  }
  let costs = plan.promotion_costs([0], scope, _ => false)
  // Field 1 cannot pay for the binding by itself. Rejection must leave
  // the full cost for field 0, which can pay for both fields.
  assert_eq(costs[1].node_delta(), 1)
  assert_false(costs[1].admit())
  let selected = Set([])
  let mut before = measure(selected)
  for id in [0, 1] {
    selected.insert(id)
    let after = measure(selected)
    assert_eq(costs[id].node_delta(), after.0 - before.0)
    assert_eq(costs[id].accesses, after.1 - before.1)
    assert_true(costs[id].admit())
    before = after
  }
}

///|
test "promotion reprices repeated exits when a region splits" {
  let source = resource_fixture()
  let target = resource_fixture()
  let store = source.statement(Assign(source.catalog.stored(0), Int(7)))
  let read = target.expr(target.catalog.stored(0))
  // Two distinct emitted arms reach the same target.
  source.usage.jumps.append([1, 1])
  let plan = ResourcePlan::solve(
    source.catalog,
    Map([]),
    [store, read],
    [source.usage, target.usage],
    [[1, 1], []],
  )
  let scope : RegionalResources = {
    used: Set([0]),
    incoming: plan.live[0],
    written: store.writes,
  }
  let joined = plan.promotion_costs([0, 1], scope, _ => false)[0]
  assert_eq(joined.node_delta(), -1)
  assert_eq(joined.accesses, -2)
  assert_true(joined.admit())
  let split = plan.promotion_costs([0], scope, id => id == 1)[0]
  assert_eq(split.node_delta(), 4)
  assert_eq(split.accesses, 1)
  assert_false(split.admit())
}
