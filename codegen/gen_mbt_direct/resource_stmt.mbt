///|
fn ResourceAnalyzer::block(
  self : ResourceAnalyzer,
  block : @mbt_ast.Block,
) -> ResourceEffect {
  let effect = block.statements.fold(init=no_resource_effect, (effect, stmt) => {
    effect.then(self.statement(stmt))
  })
  effect.then(
    block.result.map(value => self.expr(value)).unwrap_or(no_resource_effect),
  )
}

///|
fn ResourceAnalyzer::statement(
  self : ResourceAnalyzer,
  stmt : @mbt_ast.Stmt,
) -> ResourceEffect {
  match stmt {
    Let(pattern, _, value) => {
      self.pattern(pattern)
      self.expr(value)
    }
    LetMut(name, _, value) => {
      if name == "_env" {
        self.supported = false
      }
      self.expr(value)
    }
    Assign(dest, value) =>
      if self.catalog.place(dest) is Some(id) {
        self.usage.record(id)
        self.expr(value).then(ResourceEffect::write(id))
      } else {
        self.expr(dest).then(self.expr(value))
      }
    Augment(dest, _, value) => {
      let effect = self.expr(dest).then(self.expr(value))
      if self.catalog.place(dest) is Some(id) {
        // expr(dest) has already recorded the field and its read.
        self.usage.fields[id].accesses += 1
        effect.then(ResourceEffect::write(id))
      } else {
        effect
      }
    }
    Eval(value) | Assert(value) => self.expr(value)
    Return(value) | Raise(value) => { ..self.expr(value), exits: true, }
    Continue(values) | ContinueTo(_, values) =>
      { ..self.expressions(values), exits: true, }
    Break(value) | BreakTo(_, value) =>
      {
        ..value.map(value => self.expr(value)).unwrap_or(no_resource_effect),
        exits: true,
      }
    LabelledLoop(_, loop_) => self.statement(loop_)
    Guard(condition, no) => self.expr(condition).then(self.block(no).optional())
    While(condition, body) =>
      self.expr(condition).then(self.block(body)).optional()
    For(initial, condition, steps, body) => {
      for (name, _) in initial {
        if name == "_env" {
          self.supported = false
        }
      }
      let iteration = condition
        .map(value => self.expr(value))
        .unwrap_or(no_resource_effect)
        .then(self.block(body))
        .then(self.expressions(steps.map(pair => pair.1)))
      self.expressions(initial.map(pair => pair.1)).then(iteration.optional())
    }
    ForEach(patterns, value, body) => {
      for pattern in patterns {
        self.pattern(pattern)
      }
      self.expr(value).then(self.block(body).optional())
    }
    LocalFunction(function) => {
      let effect = self.block(function.body)
      if !effect.reads.is_empty() || !effect.writes.is_empty() {
        self.supported = false
      }
      no_resource_effect
    }
    Comment(_) => no_resource_effect
  }
}
