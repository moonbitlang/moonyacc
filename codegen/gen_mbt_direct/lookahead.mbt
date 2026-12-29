///|
// Apply the storage change after partitioning. Counting the removed resets
// during layout trials can push more blocks into already large regions.
fn Emitter::reuse_array_positions(self : Emitter) -> Emitter {
  guard self.input_mode is Array && self.support.tracks_positions() else {
    return self
  }
  let emitter = { ..self, reuse_positions: true, }
  // Removing last_pos changes the frame indices and helper effects only
  // when positions belong to the scalar resource catalog.
  guard self.uses_context() &&
    self.resources is Some(plan) &&
    plan.catalog.names.contains("last_pos") else {
    return emitter
  }
  let probe = { ..emitter, resources: None, resource_regions: [], }
  Emitter::{ ..probe, resources: probe.analyze_resources(), }.select_resources()
}

///|
fn Emitter::needs_last_pos(self : Emitter) -> Bool {
  self.input_mode is Array &&
  self.support.tracks_positions() &&
  !self.reuse_positions
}

///|
fn Emitter::lookahead_position_slot(self : Emitter) -> SlotType {
  if self.reuse_positions {
    slot_type(Position, self.meta.position_data_type)
  } else {
    value_slot(Position, self.meta.position_data_type)
  }
}

///|
/// Ready distinguishes an empty cache from cached end-of-input. Only the
/// per-token fields need to be reset on consumption.
fn Emitter::lookahead_storage(
  self : Emitter,
  reset~ : Bool = false,
) -> Array[(@mbt_ast.Field, @mbt_ast.Expr)] {
  let fields : Array[(@mbt_ast.Field, @mbt_ast.Expr)] = [
    (
      { name: "_yy_token_token", type_: Option(type_("Token")), mutable: true, },
      Ident("None"),
    ),
  ]
  if self.cache_ready {
    fields.push(
      (
        { name: "_yy_token_ready", type_: type_("Bool"), mutable: true, },
        Bool(false),
      ),
    )
  }
  if self.cache_json {
    fields.push(
      (
        { name: "_yy_token_value", type_: type_("Json"), mutable: true, },
        call("Json::null", []),
      ),
    )
  }
  if self.support.tracks_positions() && !(reset && self.reuse_positions) {
    let slot = self.lookahead_position_slot()
    for name in ["start", "end"] {
      fields.push(
        (
          { name: "_yy_token_" + name, type_: slot.type_, mutable: true, },
          slot.initial,
        ),
      )
    }
  }
  fields
}

///|
fn Emitter::cached(self : Emitter, name : String) -> @mbt_ast.Expr {
  let value = self.machine("_yy_token_" + name)
  if (name == "start" || name == "end") &&
    self.lookahead_position_slot().optional {
    dot_call(value, "unwrap", [])
  } else {
    value
  }
}

///|
fn Emitter::cached_position(
  self : Emitter,
  end~ : Bool = false,
) -> @mbt_ast.Expr {
  if !self.support.tracks_positions() {
    return Unit
  }
  self.cached(if end { "end" } else { "start" })
}

///|
/// A missing span denotes physical end-of-input. A grammar EOF token has a
/// real span like any other token. Publish Ready only after the full update.
fn Emitter::cache(
  self : Emitter,
  token : @mbt_ast.Expr,
  value : @mbt_ast.Expr,
  span : (@mbt_ast.Expr, @mbt_ast.Expr)?,
) -> Array[@mbt_ast.Stmt] {
  let statements : Array[@mbt_ast.Stmt] = [
    Assign(self.machine("_yy_token_token"), token),
  ]
  if self.cache_json {
    statements.push(Assign(self.machine("_yy_token_value"), value))
  }
  if self.support.tracks_positions() {
    let slot = self.lookahead_position_slot()
    fn store(name : String, position : @mbt_ast.Expr) {
      let v = if slot.optional { call("Some", [position]) } else { position }
      statements.push(Assign(self.machine("_yy_token_" + name), v))
    }
    match span {
      Some((start, end)) => {
        store("start", start)
        store("end", end)
      }
      // With an empty cache, end still holds the last consumed position
      // or the initial position if the input was empty.
      None if self.reuse_positions =>
        store("start", self.machine("_yy_token_end"))
      None => {
        store("start", self.machine("last_pos"))
        store("end", self.machine("last_pos"))
      }
    }
  }
  if self.cache_ready {
    statements.push(Assign(self.machine("_yy_token_ready"), Bool(true)))
  }
  statements
}

///|
/// Always release the token and cached JSON payload on consumption.
fn Emitter::consume_lookahead(self : Emitter) -> Array[@mbt_ast.Stmt] {
  let statements : Array[@mbt_ast.Stmt] = []
  if self.needs_last_pos() {
    statements.push(
      Assign(self.machine("last_pos"), self.cached_position(end=true)),
    )
  }
  for (field, initial) in self.lookahead_storage(reset=true) {
    statements.push(Assign(self.machine(field.name), initial))
  }
  statements
}
