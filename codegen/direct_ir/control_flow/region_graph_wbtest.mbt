///|
fn grouped_test_plan(
  edges : Array[Array[Int32]],
  roots : Array[Int32],
  groups : Array[Array[Int32]],
) -> Plan raise InvalidControl {
  let source = graph_program(edges, roots)
  let graph = Graph::new(source)
  build_plan(source, graph, graph.loop_forest(), groups, None)
}

///|
test "two-level control preserves every three-node graph with multiple entries" {
  for bits in 0..<512 {
    let edges = Array::makei(3, from => {
      [0, 1, 2].filter(to => (bits & (1 << (from * 3 + to))) != 0)
    })
    for roots in [[0], [0, 1, 2]] {
      let split = grouped_test_plan(edges, roots, [[0], [1, 2]])
      let fused = split.fuse_regions()
      fused.validate()
      assert_true(fused.region_control is Some(_))
    }
  }
}

///|
test "two exits to the same region retain different block entries" {
  let split = grouped_test_plan([[1, 2], [0], [0]], [0, 2], [[0], [1, 2]])
  let fused = split.fuse_regions()
  assert_eq(fused.regions[1].entries, [1, 2])
  assert_true(fused.address(1) != fused.address(2))
  let inner = fused.transfers(0)
  assert_true(inner[1] is Exit && inner[2] is Exit)
  let outer = fused.region_control.unwrap().routes_for(0).unwrap()
  assert_eq(outer.length(), 1)
  assert_true(outer.contains(1))

  let addresses = fused.addresses.copy()
  addresses[2] = addresses[1]
  assert_true(
    try {
      { ..fused, addresses, }.validate()
      false
    } catch {
      _ => true
    },
  )
}

///|
test "single-entry cuts preserve all three-node graphs and exported destinations" {
  for bits in 0..<512 {
    let edges = Array::makei(3, from => {
      [0, 1, 2].filter(to => (bits & (1 << (from * 3 + to))) != 0)
    })
    for roots in [[0], [0, 1, 2]] {
      let original = grouped_test_plan(edges, roots, [[0], [1, 2]])
      let cut = original.split_entries()
      cut.validate()
      assert_eq(cut.stride, 1)
      for id, region in cut.regions {
        guard! region.entries is [entry]
        assert_eq(cut.address(entry), id)
        for node in region.members {
          assert_eq(original.owner[node], original.owner[entry])
          for target in edges[node] {
            if cut.owner[target] != id {
              assert_true(cut.transfers(node)[target] is Exit)
              assert_eq(cut.regions[cut.address(target)].entries, [target])
            }
          }
        }
      }
    }
  }
}

///|
test "a shared join becomes an entry and retains its dominated loop and tail" {
  let original = grouped_test_plan(
    [[1, 2], [3], [3], [4, 5], [3], [6], []],
    [0],
    [[0], [1, 2, 3, 4, 5, 6]],
  )
  let cut = original.split_entries()
  assert_eq(cut.regions.length(), 4)
  assert_eq(cut.regions[cut.address(3)].members, [3, 4, 5, 6])
  assert_true(cut.transfers(1)[3] is Exit)
  assert_true(cut.transfers(2)[3] is Exit)
  assert_true(cut.transfers(4)[3] is Continue(_))
  assert_eq(cut.split_entries().addresses, cut.addresses)
}

///|
test "a region cycle has no unvalidated escape from the outer tree" {
  let source = graph_program([[1, 2], [2, 3], [1, 3], []], [0])
  let fused = analyze(source).isolate().fuse_regions()
  assert_eq(loop_counts(fused.region_control.unwrap()), (0, 1))
  // Use a well-formed tree for a different graph of the same size.
  let other = analyze(graph_program([[1], [2], [3], []], [0]))
    .isolate()
    .fuse_regions()
  let wrong = { ..fused, region_control: other.region_control, }
  assert_true(
    try {
      wrong.validate()
      false
    } catch {
      _ => true
    },
  )
}

///|
test "single region needs no outer tree" {
  let original = graph_plan(graph_program([[1], []], [0]))
  assert_true(original.fuse_regions().region_control is None)
}

///|
test "fusion costing replaces crossed function boundaries with their outer routes" {
  let plan = grouped_test_plan([[1], [2], [3], []], [0], [[0, 1], [2, 3]])
  let split = plan.transfer_cost()
  let fused = plan.fuse_regions().transfer_cost()
  assert_eq(split.exits, 1)
  assert_eq(fused.exits, 0)
  assert_eq(fused.selectors, 0)
  assert_true(fused.no_worse_than(split))
}
