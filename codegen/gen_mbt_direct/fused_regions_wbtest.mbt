///|
test "a fused exit preserves the block entry separately from the outer selector" {
  let scope : RegionScope = { region: 3, routes: { 5: Dispatch(7), 6: Next }, }
  assert_true(
    scope.exit(5, Some(41))
    is [
      Assign(Ident("_yy_region_entry"), Int(41)),
      Assign(Ident("_yy_region_control"), Int(5)),
      ContinueTo("_yy_region_loop_7", [Unit]),
    ],
  )
  assert_true(
    scope.exit(5, Some(42)) is [Assign(Ident("_yy_region_entry"), Int(42)), ..],
  )
  assert_true(scope.exit(6, None) is [BreakTo("_yy_leave_region_3", None)])
}

///|
test "inner and outer jumps with the same scope number use separate labels" {
  let scope : RegionScope = {
    region: 1,
    routes: { 2: Break(0), 3: Continue(0) },
  }
  assert_true(scope.exit(2, None) is [BreakTo("_yy_region_scope_0", None)])
  assert_true(
    ControlLevel::Blocks.transfer(2, Break(0)) is [BreakTo("_yy_scope_0", None)],
  )
  assert_true(scope.exit(3, None) is [ContinueTo("_yy_region_loop_0", [Unit])])
  assert_true(
    ControlLevel::Blocks.transfer(3, Continue(0))
    is [ContinueTo("_yy_loop_0", [Unit])],
  )
}

///|
test "fusion trials are bounded independently of the number of LR states" {
  assert_false(can_trial_fusion(20, 1))
  assert_true(can_trial_fusion(FUSION_BLOCK_LIMIT, FUSION_REGION_LIMIT))
  assert_false(can_trial_fusion(FUSION_BLOCK_LIMIT + 1, 2))
  assert_false(can_trial_fusion(100, FUSION_REGION_LIMIT + 1))
}

///|
test "removed selectors can pay for limited body growth" {
  assert_true(fusion_fits(400, 405, 5))
  assert_false(fusion_fits(400, 406, 5))
  assert_false(fusion_fits(400, 451, 100))
  assert_true(fusion_fits(400, 389, 0))
}
