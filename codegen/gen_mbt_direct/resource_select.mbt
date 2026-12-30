///|
// Change in emission_cost and frame accesses relative to leaving one
// scalar in the frame. Only the helper result binding can be shared.
priv struct PromotionCost {
  mut nodes : Int32
  mut accesses : Int32
  bindings : Array[Ref[Bool]]
}

///|
fn PromotionCost::transfer(self : PromotionCost) -> Unit {
  // A save or reload adds an assignment, a field expression and one access.
  self.nodes += 2
  self.accesses += 1
}

///|
// Count exactly the synchronization emitted by ResourcePlan::invoke. A
// helper call needs a result binding if any selected field synchronizes.
// Charge it to the first accepted field at that site, once per call.
fn charge_helper(
  costs : Map[Int32, PromotionCost],
  effect : ResourceEffect,
  written : Set[Int32],
) -> Unit {
  let observed = effect.observed()
  let bound = Ref(false)
  for id, cost in costs {
    let save = written.contains(id) && observed.contains(id)
    let reload = effect.writes.contains(id)
    if save || reload {
      cost.bindings.push(bound)
    }
    if save {
      cost.transfer()
    }
    if reload {
      cost.transfer()
    }
  }
}

///|
// Field reads and writes are independent of the cut. Entry loads and
// live-out stores are priced for the current partition, including when
// splitting a region turns a previously local jump into an exit.
fn ResourcePlan::promotion_costs(
  self : ResourcePlan,
  members : Array[Int32],
  available : RegionalResources,
  exits : (Int32) -> Bool,
) -> Map[Int32, PromotionCost] {
  let costs : Map[Int32, PromotionCost] = Map([])
  for id in available.used {
    let load = if available.incoming.contains(id) { 1 } else { 0 }
    // One declaration, plus a field read only for live-ins.
    costs[id] = { nodes: 1 + load, accesses: load, bindings: [], }
  }
  let before = self.written_before(members)
  for label in members {
    let usage = self.usage[label]
    for id, field in usage.fields {
      // Replacing a Field with an Ident removes one AST node. Compound
      // assignments save both accesses to that field.
      let cost = costs[id]
      cost.nodes -= field.nodes
      cost.accesses -= field.accesses
    }
    let written = resource_union(before[label], self.effects[label].writes)
    for target in usage.jumps {
      if exits(target) {
        for id in written {
          if self.live[target].contains(id) && costs.get(id) is Some(cost) {
            cost.transfer()
          }
        }
      }
    }
    for effect in usage.calls {
      charge_helper(costs, effect, written)
    }
  }
  costs
}

///|
fn PromotionCost::node_delta(self : PromotionCost) -> Int32 {
  let mut nodes = self.nodes
  for bound in self.bindings {
    if !bound.val {
      nodes += 1
    }
  }
  nodes
}

///|
fn PromotionCost::admit(self : PromotionCost) -> Bool {
  if self.accesses >= 0 || self.node_delta() > 0 {
    return false
  }
  for bound in self.bindings {
    bound.val = true
  }
  true
}

///|
/// Preserve the greedy order and both admission criteria without rendering
/// a whole region for every candidate. Keep only fields that reduce frame
/// accesses without increasing the number of emitted operations.
fn Emitter::select_resources(self : Emitter) -> Emitter {
  guard self.resources is Some(plan) && self.uses_context() else { return self }
  let scopes = self.control.regions.mapi((region, body) => {
    let available = self.regional_resources(region)
    if available.used.is_empty() {
      return available
    }
    let costs = plan.promotion_costs(body.members, available, target => {
      self.control.owner[target] != region
    })
    let ids = available.used.to_array()
    ids.sort()
    let used = Set([])
    for id in ids {
      if costs[id].admit() {
        used.insert(id)
      }
    }
    { ..available, used, }
  })
  { ..self, resource_regions: scopes, }
}
