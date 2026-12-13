///|
/// Contract each region to one node. Distinct incoming block addresses stay
/// on the original edges; only their common outer destination is deduplicated.
fn Plan::region_graph(self : Plan) -> Graph {
  let successors = self.regions.mapi((id, region) => {
    let edges = region.members
      .iter()
      .flat_map(label => {
        self.source.blocks[label].terminator.successors().iter()
      })
    let targets = edges
      .map(label => self.owner[label])
      .filter(owner => owner != id)
    let row = Set::from_iter(targets).to_array()
    row.sort()
    row
  })
  Graph::from_successors(
    successors,
    Set(self.source.entries.map(e => self.owner[e.block])),
  )
}

///|
fn Graph::check_region_control(
  self : Graph,
  control : Control,
) -> Unit raise InvalidControl {
  check_control(
    control,
    Set(self.successors.mapi((id, _) => id)),
    self.roots.to_array(),
    region => self.successors[region],
    Set([]),
  )
}

///|
/// Add lexical routes between the regions of an already checked plan.
/// The per-block routes and the entry address for each block stay paired.
pub fn Plan::fuse_regions(self : Plan) -> Plan raise InvalidControl {
  self.validate()
  if self.regions.length() <= 1 || self.region_control is Some(_) {
    return self
  }
  let graph = self.region_graph()
  let control = graph.structure(graph.loop_forest()).unwrap()
  graph.check_region_control(control)
  { ..self, region_control: Some(control), }
}

///|
/// Refine a split plan so that a region number identifies one exact entry.
/// Treat every exported block as a root for dominance. A join reached from
/// distinct roots has no common dominator and starts its own region. All
/// other blocks stay with their highest real dominator, including loop bodies.
pub fn Plan::split_entries(self : Plan) -> Plan raise InvalidControl {
  self.validate()
  require(self.region_control is None, "cannot subdivide a fused plan")
  if self.stride == 1 {
    return self
  }
  let graph = Graph::new(self.source)
  let roots = Set::from_iter(
    self.regions.iter().flat_map(r => r.entries.iter()),
  )
  let dom = Graph::{ ..graph, roots, }.dominators()
  let groups : Array[Array[Int32]] = []
  let by_header : Map[Int32, Array[Int32]] = Map([])
  for region in self.regions {
    for node in region.members {
      let mut header = node
      // Each original entry is a root, so this walk stays within the
      // original region and cannot exceed its node budget.
      while dom.parent[header] != dom.root {
        header = dom.parent[header]
      }
      require(self.owner[node] == self.owner[header], "crossed region cut")
      let members = by_header.get_or_init(header, () => {
        let members = []
        groups.push(members)
        members
      })
      members.push(node)
    }
  }
  // Recompute entries and check every edge on the original graph. The
  // extra roots above are a partitioning aid only.
  let split = build_plan(self.source, graph, graph.loop_forest(), groups, None)
  require(split.stride == 1, "region still has multiple entries")
  split
}
