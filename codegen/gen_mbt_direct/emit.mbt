///|
/// Assemble runtime storage, structured regions and public entry wrappers.
fn Emitter::parser_items(
  self : Emitter,
  no_comments~ : Bool,
) -> Array[@mbt_ast.Item] {
  let items = [self.result_item()]
  let layout = self.state_layout
  if self.has_stack && !(layout is ContextStack) {
    items.push(
      @mbt_ast.item(
        Struct("YYStateStack", self.state_stack_fields().map(pair => pair.0)),
        visibility=Private,
      ),
    )
  }
  if self.program.blocks.any(b => {
      b.all_instructions().any(i => i is (EnsureLookahead | LoadLookahead))
    }) {
    items.append(self.token_items())
  }
  if self.uses_context() {
    items.push(self.context_item())
    items.append(self.shared_helpers())
  }
  items.push(self.parse_item(no_comments))
  if self.uses_context() {
    for region in 0..<self.control.regions.length() {
      items.push(self.region_item(region, no_comments))
    }
  }
  for index, entry in self.program.entries {
    items.push(self.entry_item(index, entry))
  }
  if self.journal {
    items.push(state_extend_undo_item(layout))
    items.push(state_push_item(layout, journal=true))
  }
  let has_plain_push = if self.diagnostics {
    self.checkpoints.has_unprotected_push(self.program)
  } else {
    self.program.blocks.any(b => b.all_instructions().any(i => i is Push(_)))
  }
  if has_plain_push {
    items.push(state_push_item(layout, journal=false))
  }
  if !(layout is ArrayStack) && (self.journal || has_plain_push) {
    items.push(state_grow_item(layout))
  }
  if self.has_stack {
    if self.physical_saves {
      items.push(state_checkpoint_item(layout, journal=self.journal))
    }
    if self.diagnostics {
      items.push(state_snapshot_item(layout, journal=self.journal))
    }
  }
  items
}

///|
fn Emitter::shared_helpers(self : Emitter) -> Array[@mbt_ast.Item] {
  if !self.uses_context() {
    return []
  }
  let items = []
  if !self.region_errors.is_empty() {
    items.push(self.stop_item())
  }
  if (!self.optimize_resources || self.input_mode is Array) &&
    self.program.blocks.any(b => {
      b.all_instructions().any(i => i is (EnsureLookahead | LoadLookahead))
    }) {
    items.push(self.input_item())
  }
  items
}
