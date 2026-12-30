///|
fn ResourceAnalyzer::expressions(
  self : ResourceAnalyzer,
  values : Array[@mbt_ast.Expr],
) -> ResourceEffect {
  values.fold(init=no_resource_effect, (effect, value) => {
    effect.then(self.expr(value))
  })
}

///|
fn ResourceAnalyzer::arguments(
  self : ResourceAnalyzer,
  args : Array[@mbt_ast.Argument],
) -> ResourceEffect {
  args.fold(init=no_resource_effect, (effect, arg) => {
    effect.then(
      match arg {
        Positional(value) | Labelled(_, value) => self.expr(value)
        ForwardOptional("_env") => {
          self.supported = false
          no_resource_effect
        }
        ForwardOptional(_) => no_resource_effect
      },
    )
  })
}

///|
fn ResourceAnalyzer::pattern(
  self : ResourceAnalyzer,
  pattern : @mbt_ast.Pattern,
) -> Unit {
  match pattern {
    Bind("_env") | As(_, "_env") => self.supported = false
    Tuple(parts) | Constructor(_, parts) | Or(parts) =>
      for part in parts {
        self.pattern(part)
      }
    As(part, _) => self.pattern(part)
    _ => ()
  }
}

///|
/// Analyze target AST, never rendered source. The frame is private and cannot
/// escape: only registered helpers may receive it. New captures/aliases disable
/// promotion until their effects have an explicit owner.
fn ResourceAnalyzer::expr(
  self : ResourceAnalyzer,
  expr : @mbt_ast.Expr,
) -> ResourceEffect {
  if self.catalog.place(expr) is Some(id) {
    self.usage.record(id)
    return { ..no_resource_effect, reads: Set([id]), }
  }
  match expr {
    Ident("_env") | Verbatim(_) => {
      self.supported = false
      no_resource_effect
    }
    // Reading another frame field does not export the frame itself. Buffers,
    // tokens and the lexer closure have a separate ownership protocol.
    Field(Ident("_env"), Named(_)) => no_resource_effect
    Ident(_) | Int(_) | Bool(_) | String(_) | Char(_) | Unit =>
      no_resource_effect
    Call(Ident(name), [Positional(Ident("_env"))]) if self.helpers.get(name)
      is Some(effect) => {
      self.usage.calls.push(effect)
      effect
    }
    Call(callee, args) | MethodCall(callee, _, args) =>
      self.expr(callee).then(self.arguments(args))
    Field(value, _) | Unary(_, value) | Ascribe(value, _) => self.expr(value)
    Is(value, pattern) => {
      self.pattern(pattern)
      self.expr(value)
    }
    Binary(And | Or, left, right) =>
      self.expr(left).then(self.expr(right).optional())
    Index(left, right) | Binary(_, left, right) | Range(left, right, _) =>
      self.expr(left).then(self.expr(right))
    Slice(value, first, last) =>
      self
      .expr(value)
      .then(first.map(value => self.expr(value)).unwrap_or(no_resource_effect))
      .then(last.map(value => self.expr(value)).unwrap_or(no_resource_effect))
    Tuple(values) | Array(values) => self.expressions(values)
    Map(pairs) =>
      pairs.fold(init=no_resource_effect, (effect, pair) => {
        effect.then(self.expr(pair.0)).then(self.expr(pair.1))
      })
    Record(_, fields) => self.expressions(fields.map(pair => pair.1))
    Lambda(_, body) => {
      let effect = self.block(body)
      if !effect.reads.is_empty() || !effect.writes.is_empty() {
        self.supported = false
      }
      no_resource_effect
    }
    If(condition, yes, no) =>
      self
      .expr(condition)
      .then(
        self
        .block(yes)
        .choice(no.map(body => self.block(body)).unwrap_or(no_resource_effect)),
      )
    Match(value, arms) => {
      let branches = arms.map(pair => {
        self.pattern(pair.0)
        self.block(pair.1)
      })
      let joined = if branches.is_empty() {
        no_resource_effect
      } else {
        branches[1:].fold(init=branches[0], (left, right) => left.choice(right))
      }
      self.expr(value).then(joined)
    }
    // A labelled block executes once. The existing may-exit summary keeps
    // early/outer breaks conservative without pretending this is a loop.
    Block(body) | LabelledBlock(_, body) => self.block(body)
  }
}
