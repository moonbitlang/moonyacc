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
