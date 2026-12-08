///|
// Bound the one extra O2 trial before building the region graph. The inner
// limit bounds the number of live block interfaces; the outer limit bounds
// how many region bodies can nest in the same generated function.
const FUSION_BLOCK_LIMIT = 256

///|
const FUSION_REGION_LIMIT = 32

///|
// Executable AST units, as counted by structured_cost. This absolute ceiling
// also limits growth when the split parser itself is already expensive.
const FUSION_COST_LIMIT = 8192

///|
fn can_trial_fusion(blocks : Int32, regions : Int32) -> Bool {
  regions > 1 && regions <= FUSION_REGION_LIMIT && blocks <= FUSION_BLOCK_LIMIT
}

///|
// One removed dispatch site can pay for one additional emitted operation,
// e.g. an array read inlined in place of a frame helper. Retain the 1/8
// growth ceiling also used by continuation layout repairs.
fn fusion_fits(
  split_size : Int32,
  fused_size : Int32,
  saved_choices : Int32,
) -> Bool {
  fused_size - split_size <= Int32::min(split_size / 8, saved_choices)
}

///|
/// Select an emission layout once, after the last checked O2 CFG rewrite.
/// Keep the existing cut and all stack/diagnostic proofs. Only the physical
/// storage and the routing between the logical regions change.
fn Emitter::select_fusion(self : Emitter) -> Emitter {
  guard can_trial_fusion(
    self.program.blocks.length(),
    self.control.regions.length(),
  ) else {
    return self
  }
  let before = self.control.transfer_cost()
  guard before.exits > 0 else { return self }
  let control = self.control.fuse_regions() catch {
    InvalidControl(_) => return self
  }
  let after = control.transfer_cost()
  guard after.no_worse_than(before) else { return self }
  let fused = { ..self, control, resources: None, resource_regions: [], }
  let size = fused.structured_cost()
  // Count the actual expanded local storage, entry selectors and any helper
  // duplication alongside the frame loads and flushes in the split layout.
  let saved_choices = before.exits +
    before.selectors +
    before.entries -
    (after.exits + after.selectors + after.entries)
  guard size <= FUSION_COST_LIMIT &&
    fusion_fits(self.structured_cost(), size, saved_choices) else {
    return self
  }
  fused
}
