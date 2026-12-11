///|
/// Competing region cuts share one global analysis and the same storage facts.
/// A more aggressive grouping must improve control transfers and must not
/// increase the actual emitted AST; it never receives guessed LR facts.
fn Emitter::choose_partitions(
  self : Emitter,
  prepared : @direct_ir.PreparedProgram,
  analysis : @control_flow.Analysis,
) -> Emitter {
  let mut current = self
  let policies = if self.locality {
    [@control_flow.WholeLoops, Joins, FixedSuccessors]
  } else {
    [@control_flow.WholeLoops]
  }
  for partitioning in policies {
    let control = analysis.plan(costs=self.block_estimates, partitioning~) catch {
      InvalidControl(message) => abort(message)
    }
    let before = current.control.transfer_cost()
    let after = control.transfer_cost()
    if !after.no_worse_than(before) || !improved_transfers(before, after) {
      continue
    }
    let candidate = Emitter::{
      ..Emitter::with_plan(
        prepared,
        self.meta,
        self.support,
        self.input_mode,
        control,
        optimize_resources=self.optimize_resources,
      ),
      block_estimates: self.block_estimates,
      resources: self.resources,
      locality: self.locality,
    }.select_resources()
    if candidate.structured_cost() <= current.structured_cost() {
      current = candidate
    }
  }
  current
}

///|
/// Only the final split O2 layout uses direct calls. Block liveness, slots
/// and stack proofs still describe the same program. Recompute the facts
/// that depend on the cut before emitting any calls between regions.
fn Emitter::link_regions(self : Emitter) -> Emitter {
  guard self.uses_context() else { return self }
  let split = if self.control.stride == 1 {
    self
  } else {
    let control = self.control.split_entries() catch {
      InvalidControl(message) => abort(message)
    }
    Emitter::{
      ..self,
      control,
      region_errors: error_regions(control),
      resource_regions: [],
    }.select_resources()
  }
  { ..split, chain_regions: true, }
}
